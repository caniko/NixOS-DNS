/*
  This is a bit of a special thing since unlike every other `utils.*` namespace this is not a set but a function returning a set.
  The only function input is pkgs and it expects the nixpkgs package set. This is done in this way to keep this functions pure.
*/
{ lib, utils }:
pkgs:
let
  writeYaml = name: value: (pkgs.formats.yaml { }).generate name value;
  generate = utils.generate pkgs;
in
{

  /*
    Generates zonefiles from dnsConfig

    Type:
      utils.generate.zoneFiles :: Attr -> [ Files ]
  */
  zoneFiles =
    # expects the dnsConfig module output as a input
    config: generate.linkZoneFiles (utils.domains.getDnsConfig config);

  /*
    Type:
      utils.generate.linkZoneFiles :: Attr -> [ Files ]
  */
  linkZoneFiles =
    # takes the output from utils.domains.getDnsConfig
    config:
    pkgs.linkFarm "zones" (
      lib.mapAttrsToList (name: value: {
        inherit name;
        path = utils.zonefiles.write name value;
      }) config
    );
  /*
    Takes a Attrset like
    ```nix
      {
        inherit dnsConfig;
        config = { };
        zones = { };

        # optionally
        manager = { };
      }
    ```
    Everything except for dnsConfig is a 1:1 map of the octodns config yaml described in their docs.
  */
  octodnsConfig =
    # The required config
    config:
    let
      cfg = utils.octodns.makeConfigAttrs config;
    in
    writeYaml "config.yaml" (
      lib.recursiveUpdate cfg {
        providers.config.directory = generate.linkZoneFiles (
          utils.octodns.fakeSOA (utils.domains.getDnsConfig config.dnsConfig)
        );
      }
    );

  /*
    Generates a complete octoDNS Cloudflare configuration directory containing
    config.yaml, YAML-provider zone files, and an octodns-sync wrapper for
    file-backed tokens.

    Type:
      utils.generate.cloudflareConfig :: Attr -> Path
  */
  cloudflareConfig =
    settings:
    let
      agenix = settings.agenix or null;

      cloudflare = utils.cloudflare.makeConfigAttrs (
        (builtins.removeAttrs settings [ "agenix" ])
        // {
          dnsConfig = utils.domains.getDnsConfig settings.dnsConfig;
        }
      );

      zoneDirectory = pkgs.linkFarm "cloudflare-zones" (
        lib.mapAttrsToList (zone: records: {
          name = "${zone}.yaml";
          path = builtins.toFile "${zone}.yaml" (
            utils.cloudflare.renderZoneYaml records cloudflare.zoneComments.${zone}
          );
        }) cloudflare.zoneRecords
      );

      config = lib.recursiveUpdate cloudflare.configAttrs {
        providers.config.directory = zoneDirectory;
      };

      configFile = writeYaml "config.yaml" config;

      substitutionScript =
        if agenix == null then
          null
        else
          utils.cloudflare.mkSubstitutionScript pkgs {
            records = agenix.records or [ ];
            extraEnvIdentities = agenix.identityPaths or [ ];
          };

      wrapper =
        if agenix != null then
          utils.cloudflare.mkSyncWrapper pkgs {
            inherit substitutionScript;
            cloudflareToken = agenix.cloudflareToken or { };
            extraEnvIdentities = agenix.identityPaths or [ ];
            cache = agenix.cache or { enable = false; };
          }
        else if cloudflare.fileToken == null then
          null
        else
          pkgs.writeShellScript "octodns-sync-cloudflare" ''
            set -eu
            export ${cloudflare.fileToken.envName}="$(cat ${lib.escapeShellArg cloudflare.fileToken.path})"
            exec ${pkgs.octodns}/bin/octodns-sync --config-file "$1/config.yaml" "''${@:2}"
          '';
      baseConfig = pkgs.linkFarm "cloudflare-octodns" [
        {
          name = "config.yaml";
          path = configFile;
        }
        {
          name = "zones";
          path = zoneDirectory;
        }
      ];
    in
    if agenix != null then
      pkgs.runCommand "cloudflare-octodns" { } ''
        ${pkgs.coreutils}/bin/mkdir -p "$out"
        ${pkgs.coreutils}/bin/cp -R --no-preserve=mode ${baseConfig}/. "$out"
        ${pkgs.coreutils}/bin/chmod -R u+w "$out"
        ${pkgs.coreutils}/bin/install -m 0755 ${wrapper} "$out/octodns-sync-cloudflare"
      ''
    else if wrapper != null then
      pkgs.linkFarm "cloudflare-octodns" [
        {
          name = "config.yaml";
          path = configFile;
        }
        {
          name = "zones";
          path = zoneDirectory;
        }
        {
          name = "octodns-sync-cloudflare";
          path = wrapper;
        }
      ]
    else
      baseConfig;
}
