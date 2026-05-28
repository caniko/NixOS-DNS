{ lib, utils }:
let
  normalizeName = name: if name == "@" then "" else name;

  normalizeType = lib.toUpper;

  toRecordType = normalizeType;

  ensureTrailingDot = value: if lib.hasSuffix "." value then value else "${value}.";

  stripZone = zone: name: if name == zone then "" else lib.removeSuffix ".${zone}" name;

  tokenToEnvName =
    token: if token.type == "file" && token ? envName then token.envName else "CLOUDFLARE_API_TOKEN";

  tokenToValue =
    token:
    if token.type == "env" then
      "env/${token.name}"
    else if token.type == "literal" then
      token.value
    else if token.type == "file" then
      "env/${tokenToEnvName token}"
    else
      throw "unsupported Cloudflare token type '${token.type}'";

  scalarToYaml =
    value:
    if value == null then
      "null"
    else if builtins.isBool value then
      lib.boolToString value
    else if builtins.isInt value then
      builtins.toString value
    else
      builtins.toJSON value;

  hasNestedValue = value: builtins.isAttrs value || builtins.isList value;

  yamlLines =
    indent: value:
    let
      spaces = lib.concatStrings (lib.replicate indent " ");
    in
    if builtins.isAttrs value then
      lib.flatten (
        lib.mapAttrsToList (
          name: child:
          if hasNestedValue child then
            [ "${spaces}${scalarToYaml name}:" ] ++ yamlLines (indent + 2) child
          else
            [ "${spaces}${scalarToYaml name}: ${scalarToYaml child}" ]
        ) value
      )
    else if builtins.isList value then
      lib.flatten (
        builtins.map (
          child:
          if hasNestedValue child then
            [ "${spaces}-" ] ++ yamlLines (indent + 2) child
          else
            [ "${spaces}- ${scalarToYaml child}" ]
        ) value
      )
    else
      [ "${spaces}${scalarToYaml value}" ];

  toYaml = value: "${lib.concatLines (yamlLines 0 value)}";

  mkRecordEntry =
    recordType: record:
    let
      type = toRecordType recordType;
      base = utils.octodns.recordMetadata record // {
        inherit type;
      };
      values =
        if recordType == "mx" then
          {
            values = builtins.map (value: {
              exchange = ensureTrailingDot value.exchange;
              inherit (value) preference;
            }) record.data;
          }
        else if recordType == "srv" then
          {
            values = builtins.map (
              value:
              value
              // {
                target = ensureTrailingDot value.target;
              }
            ) record.data;
          }
        else if recordType == "uri" then
          { values = record.data; }
        else if recordType == "caa" then
          { values = record.data; }
        else if recordType == "tlsa" then
          { values = record.data; }
        else if recordType == "sshfp" then
          { values = record.data; }
        else if recordType == "ns" then
          { values = builtins.map ensureTrailingDot record.data; }
        else if recordType == "alias" then
          (
            if builtins.length record.data == 1 then
              { value = ensureTrailingDot (builtins.head record.data); }
            else
              { values = builtins.map ensureTrailingDot record.data; }
          )
        else if builtins.length record.data == 1 then
          { value = builtins.head record.data; }
        else
          { values = record.data; };
    in
    base // values;

  mkRecordComments =
    records:
    lib.unique (
      builtins.filter (value: value != null) (
        lib.mapAttrsToList (_: record: record.comment or null) records
      )
    );

  mkZoneRecords =
    zone: entries:
    lib.filterAttrs (_: records: records != [ ]) (
      lib.mapAttrs' (
        fqdn: records:
        let
          relativeName = stripZone zone fqdn;
          managedRecords = lib.filterAttrs (
            recordType: _: recordType != "soa" && !(relativeName == "" && recordType == "ns")
          ) records;
        in
        lib.nameValuePair relativeName (
          lib.mapAttrsToList (recordType: record: mkRecordEntry recordType record) managedRecords
        )
      ) entries
    );

  mkZoneComments =
    zone: entries:
    lib.filterAttrs (_: comments: comments != [ ]) (
      lib.mapAttrs' (
        fqdn: records:
        let
          relativeName = stripZone zone fqdn;
          managedRecords = lib.filterAttrs (
            recordType: _: recordType != "soa" && !(relativeName == "" && recordType == "ns")
          ) records;
        in
        lib.nameValuePair relativeName (mkRecordComments managedRecords)
      ) entries
    );

  zoneYamlLines =
    zoneRecords: zoneComments:
    lib.flatten (
      lib.mapAttrsToList (
        name: records:
        let
          comments = zoneComments.${name} or [ ];
        in
        (builtins.map (comment: "# ${comment}") comments)
        ++ [ "${scalarToYaml name}:" ]
        ++ yamlLines 2 records
      ) zoneRecords
    );

  defaultZoneSettings = {
    mode = "lenient";
    manageRecordTypes = null;
    excludeRecords = [ ];
    processors = [ ];
  };

  normalizeZoneSettings = settings: defaultZoneSettings // settings;

  zoneName = zone: if lib.hasSuffix "." zone then zone else "${zone}.";

  mkExcludeProcessorName =
    zone: record:
    "exclude-${
      lib.replaceStrings [ "." "*" "_" ] [ "-" "wildcard" "-" ] zone
    }-${lib.toLower record.type}-${
      lib.replaceStrings [ "." "*" "_" ] [ "-" "wildcard" "-" ] record.name
    }";

  mkExcludeProcessor =
    zone: record:
    lib.nameValuePair (mkExcludeProcessorName zone record) {
      class = "octodns.processor.filter.NameRejectlistFilter";
      rejectlist = [ record.name ];
      include_target = true;
    };

  secretPlaceholderForRecord =
    record:
    "__CANIX_DNS_SECRET_${lib.hashString "sha256" "${normalizeName record.name}|${normalizeType record.type}|${toString record.secretPath}|${toString record.agenixFile}"}__";

  mkSecretReplacements =
    records:
    builtins.map (record: {
      placeholder = secretPlaceholderForRecord record;
      path = if record.secretPath == null then null else toString record.secretPath;
      agenixFile = if record.agenixFile == null then null else toString record.agenixFile;
    }) records;
in
{
  inherit
    normalizeName
    normalizeType
    secretPlaceholderForRecord
    ;

  /*
    Render a Cloudflare provider token shape into the octoDNS provider value.

    Type:
      utils.cloudflare.renderToken :: Attr -> String
  */
  renderToken = tokenToValue;

  /*
    Build the octodns-cloudflare provider config.

    Type:
      utils.cloudflare.mkProviderConfig :: { token :: Attr, extraSettings :: Attr } -> Attr
  */
  mkProviderConfig =
    {
      token,
      extraSettings ? { },
    }:
    {
      class = "octodns_cloudflare.CloudflareProvider";
      token = tokenToValue token;
    }
    // lib.optionalAttrs (token.type == "literal") {
      _comment_ = "Literal Cloudflare tokens are unsafe for committed configs; prefer env or file tokens.";
    }
    // extraSettings;

  /*
    Convert a NixOS-DNS zone into octoDNS YAML-provider record attributes.

    Type:
      utils.cloudflare.mkZoneRecords :: String -> Attr -> Attr
  */
  inherit mkZoneRecords mkZoneComments;

  /*
    Render one octoDNS YAML-provider zone file with optional record comments.

    Type:
      utils.cloudflare.renderZoneYaml :: Attr -> Attr -> String
  */
  renderZoneYaml =
    zoneRecords: zoneComments: "${lib.concatLines (zoneYamlLines zoneRecords zoneComments)}";

  /*
    Build the per-record DNS secret substitution wrapper.

    Type:
      utils.cloudflare.mkSubstitutionScript :: Pkgs -> { records :: [ Attr ], extraEnvIdentities :: [ String ] } -> Derivation
  */
  mkSubstitutionScript =
    pkgs:
    {
      records,
      extraEnvIdentities ? [ ],
    }:
    let
      replacementsJson = pkgs.writeText "cloudflare-octodns-secret-records.json" (
        builtins.toJSON (mkSecretReplacements records)
      );
      substituteDnsSecrets = pkgs.writeText "cloudflare-octodns-substitute-secrets.py" (
        builtins.readFile ./cloudflare-substitute-secrets.py
      );
      legacySubstituteDnsSecrets = pkgs.writeText "cloudflare-octodns-substitute-secrets.py" (
        builtins.replaceStrings
          [
            "pathlib.Path(sys.argv[5])"
            "os.environ[\"RAGE_BIN\"]"
          ]
          [
            "pathlib.Path(\"${replacementsJson}\")"
            "\"${pkgs.rage}/bin/rage\""
          ]
          (builtins.readFile ./cloudflare-substitute-secrets.py)
      );
      defaultAgeIdentities = lib.concatStringsSep ":" (builtins.map toString extraEnvIdentities);
    in
    (pkgs.writeShellScriptBin "cloudflare-octodns-substitute" ''
      set -eu
      export RAGE_BIN=${pkgs.rage}/bin/rage
      workdir="$(${pkgs.coreutils}/bin/mktemp -d)"
      trap '${pkgs.coreutils}/bin/rm -rf "$workdir"' EXIT
      ${pkgs.coreutils}/bin/ln -s ${replacementsJson} "$workdir/-cloudflare-octodns-secret-records.json"
      ${lib.optionalString (extraEnvIdentities != [ ]) ''
        export CANIX_DNS_AGE_IDENTITIES="''${CANIX_DNS_AGE_IDENTITIES:-${defaultAgeIdentities}}"
      ''}
      cd "$workdir"
      exec ${pkgs.python3}/bin/python ${substituteDnsSecrets} \
        "$1" "$2" "$3" "-" "-cloudflare-octodns-secret-records.json" "''${@:4}"
    '')
    // {
      inherit replacementsJson substituteDnsSecrets legacySubstituteDnsSecrets;
    };

  /*
    Build an octodns-sync wrapper that substitutes DNS record secrets and
    falls back to local agenix decryption for the Cloudflare token.

    Type:
      utils.cloudflare.mkSyncWrapper :: Pkgs -> Attr -> Derivation
  */
  mkSyncWrapper =
    pkgs:
    {
      substitutionScript,
      cloudflareToken ? { },
      extraEnvIdentities ? [ ],
      octodnsPackage ? pkgs.octodns.withProviders (_: [ pkgs.octodns-providers.cloudflare ]),
      cache ? {
        enable = false;
        dir = null;
      },
    }:
    let
      cacheEnabled = cache.enable or false;
      cacheDir = cache.dir or null;
      validatedCacheDir =
        if !cacheEnabled then
          null
        else if cacheDir == null then
          throw "utils.cloudflare.mkSyncWrapper: cache.dir is required when cache.enable = true"
        else if !builtins.isString cacheDir then
          throw "utils.cloudflare.mkSyncWrapper: cache.dir must be a runtime string path, not a Nix path"
        else if lib.hasPrefix "/nix/store/" cacheDir then
          throw "utils.cloudflare.mkSyncWrapper: cache.dir must not point into /nix/store"
        else
          cacheDir;
      token = {
        secretPath = null;
        agenixFile = null;
      }
      // cloudflareToken;
      defaultAgeIdentities = lib.concatStringsSep ":" (
        builtins.map toString (extraEnvIdentities ++ [ "$HOME/.ssh/id_ssh_ed25519" ])
      );
    in
    pkgs.writeShellScript "cloudflare-octodns-sync" ''
      set -euo pipefail
      if [ "$#" -lt 1 ]; then
        echo "usage: cloudflare-octodns-sync <config-dir> [octodns-sync args...]" >&2
        exit 2
      fi
      source_config="$1"
      shift

      workdir="$(${pkgs.coreutils}/bin/mktemp -d)"
      trap '${pkgs.coreutils}/bin/rm -rf "$workdir"' EXIT
      ${pkgs.coreutils}/bin/cp -RL "$source_config"/. "$workdir/config"
      ${pkgs.coreutils}/bin/chmod -R u+w "$workdir/config"
      export CANIX_DNS_AGE_IDENTITIES="''${CANIX_DNS_AGE_IDENTITIES:-${defaultAgeIdentities}}"
      ${lib.optionalString cacheEnabled ''
        export CANIX_DNS_DECRYPT_CACHE_DIR="${validatedCacheDir}"
      ''}
      ${pkgs.python3}/bin/python ${
        substitutionScript.legacySubstituteDnsSecrets or substitutionScript.substituteDnsSecrets
      } "$workdir/config" "$source_config/zones" "$workdir/config/zones" "$@"

      decrypt_agenix_file() {
        encrypted_file="$1"
        if [ -z "$CANIX_DNS_AGE_IDENTITIES" ]; then
          return 1
        fi
        ${lib.optionalString cacheEnabled ''
          cache_dir="${validatedCacheDir}"
          ${pkgs.coreutils}/bin/mkdir -p "$cache_dir"
          ${pkgs.coreutils}/bin/chmod 0700 "$cache_dir" || {
            echo "failed to set cache dir perms to 0700: $cache_dir" >&2
            return 1
          }
          cache_dir_mode="$(${pkgs.coreutils}/bin/stat -c %a "$cache_dir")" || return 1
          if [ "$cache_dir_mode" != 700 ]; then
            echo "cache dir perms not 0700: $cache_dir" >&2
            return 1
          fi
          cache_key="$(${pkgs.coreutils}/bin/sha256sum "$encrypted_file" | ${pkgs.coreutils}/bin/cut -d' ' -f1)"
          cache_file="$cache_dir/$cache_key"
          if [ -r "$cache_file" ]; then
            cache_file_mode="$(${pkgs.coreutils}/bin/stat -c %a "$cache_file")" || return 1
            if [ "$cache_file_mode" != 600 ]; then
              echo "cache file perms not 0600: $cache_file" >&2
              return 1
            fi
            ${pkgs.coreutils}/bin/cat "$cache_file"
            return 0
          fi
        ''}
        old_ifs="$IFS"
        IFS=:
        for identity in $CANIX_DNS_AGE_IDENTITIES; do
          IFS="$old_ifs"
          if [ -r "$identity" ] && plaintext="$(${pkgs.rage}/bin/rage --decrypt --identity "$identity" "$encrypted_file")"; then
            ${lib.optionalString cacheEnabled ''
              tmp="$(${pkgs.coreutils}/bin/mktemp "$cache_dir/.tmp.XXXXXX")" || return 1
              cleanup_tmp() {
                ${pkgs.coreutils}/bin/rm -f "$tmp"
              }
              trap cleanup_tmp RETURN
              ${pkgs.coreutils}/bin/chmod 0600 "$tmp" || return 1
              printf '%s' "$plaintext" > "$tmp" || return 1
              ${pkgs.coreutils}/bin/sync -f "$tmp" || return 1
              ${pkgs.coreutils}/bin/mv -f "$tmp" "$cache_file" || return 1
              trap - RETURN
              ${pkgs.coreutils}/bin/chmod 0600 "$cache_file" || return 1
              cache_file_mode="$(${pkgs.coreutils}/bin/stat -c %a "$cache_file")" || return 1
              if [ "$cache_file_mode" != 600 ]; then
                echo "cache file perms not 0600: $cache_file" >&2
                return 1
              fi
            ''}
            printf '%s' "$plaintext"
            return 0
          fi
          IFS=:
        done
        IFS="$old_ifs"
        return 1
      }

      if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
        if [ -n "''${CLOUDFLARE_API_TOKEN_FILE:-}" ] && [ -r "$CLOUDFLARE_API_TOKEN_FILE" ]; then
          export CLOUDFLARE_API_TOKEN="$(${pkgs.coreutils}/bin/cat "$CLOUDFLARE_API_TOKEN_FILE")"
        ${lib.optionalString (token.secretPath != null) ''
          elif [ -r ${lib.escapeShellArg (toString token.secretPath)} ]; then
            export CLOUDFLARE_API_TOKEN="$(${pkgs.coreutils}/bin/cat ${lib.escapeShellArg (toString token.secretPath)})"
        ''}
        ${lib.optionalString (token.agenixFile != null) ''
          elif [ -r ${lib.escapeShellArg (toString token.agenixFile)} ]; then
            cloudflare_token="$(decrypt_agenix_file ${lib.escapeShellArg (toString token.agenixFile)})" || {
              echo "failed to decrypt Cloudflare token agenix source: ${toString token.agenixFile}" >&2
              echo "set CANIX_DNS_AGE_IDENTITIES to colon-separated age/ssh identity paths to decrypt agenix sources locally" >&2
              exit 1
            }
            export CLOUDFLARE_API_TOKEN="$cloudflare_token"
        ''}
        else
          echo "CLOUDFLARE_API_TOKEN is unset and no readable Cloudflare token file is available" >&2
          echo "set CANIX_DNS_AGE_IDENTITIES to colon-separated age/ssh identity paths to decrypt agenix sources locally" >&2
          exit 1
        fi
      fi

      exec ${octodnsPackage}/bin/octodns-sync --config-file "$workdir/config/config.yaml" "$@"
    '';

  /*
    Build all octoDNS config attributes needed for Cloudflare.

    Type:
      utils.cloudflare.makeConfigAttrs :: Attr -> Attr
  */
  makeConfigAttrs =
    {
      dnsConfig,
      token,
      zones ? null,
      extraProviderSettings ? { },
      extraGlobalConfig ? { },
    }:
    let
      zoneSettings = lib.mapAttrs (
        zone: _: normalizeZoneSettings (if zones == null then { } else zones.${zone} or { })
      ) dnsConfig;

      zoneRecords = lib.mapAttrs mkZoneRecords dnsConfig;
      zoneComments = lib.mapAttrs mkZoneComments dnsConfig;

      allowlistProcessors = lib.filterAttrs (_: value: value != null) (
        lib.mapAttrs' (
          zone: settings:
          lib.nameValuePair "manage-types-${lib.removeSuffix "." (zoneName zone)}" (
            if settings.manageRecordTypes == null then
              null
            else
              {
                class = "octodns.processor.filter.TypeAllowlistFilter";
                allowlist = settings.manageRecordTypes;
                include_target = true;
              }
          )
        ) zoneSettings
      );

      excludeProcessors = builtins.listToAttrs (
        lib.flatten (
          lib.mapAttrsToList (
            zone: settings: builtins.map (record: mkExcludeProcessor zone record) settings.excludeRecords
          ) zoneSettings
        )
      );

      processors = {
        ignore-root-ns = {
          class = "octodns.processor.filter.IgnoreRootNsFilter";
        };
      }
      // allowlistProcessors
      // excludeProcessors;

      zoneAttrs = lib.mapAttrs' (
        zone: settings:
        let
          zn = zoneName zone;
          manageTypesName = "manage-types-${lib.removeSuffix "." zn}";
          excludeProcessorNames = builtins.map (
            record: mkExcludeProcessorName zone record
          ) settings.excludeRecords;
          processorsForZone = [
            "ignore-root-ns"
          ]
          ++ lib.optional (settings.manageRecordTypes != null) manageTypesName
          ++ excludeProcessorNames
          ++ settings.processors;
        in
        lib.nameValuePair zn {
          lenient = settings.mode == "lenient";
          sources = [ "config" ];
          processors = processorsForZone;
          targets = [ "cloudflare" ];
        }
      ) zoneSettings;

      configAttrs = lib.recursiveUpdate {
        manager = {
          include_meta = false;
        };
        providers = {
          config = {
            class = "octodns.provider.yaml.YamlProvider";
            directory = null;
            default_ttl = 3600;
            enforce_order = true;
            escaped_semicolons = false;
            supports_root_ns = false;
          };
          cloudflare = utils.cloudflare.mkProviderConfig {
            inherit token;
            extraSettings = extraProviderSettings // {
              min_ttl = extraProviderSettings.min_ttl or 1;
            };
          };
        };
        inherit processors;
        zones = zoneAttrs;
      } extraGlobalConfig;
    in
    {
      inherit
        configAttrs
        zoneRecords
        zoneComments
        ;
      fileToken =
        if token.type == "file" then
          {
            envName = tokenToEnvName token;
            inherit (token) path;
          }
        else
          null;
    };

  inherit toYaml;
}
