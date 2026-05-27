{ utils }:
{
  lib,
  config,
  ...
}:
let
  cfg = config.services.canixDns.agenix;
  inherit (lib)
    literalExpression
    mkEnableOption
    mkOption
    types
    ;
in
{
  options.services.canixDns.agenix = {
    enable = mkEnableOption "NixOS-DNS agenix integration";

    identityPaths = mkOption {
      type = types.listOf types.str;
      default = config.age.identityPaths or [ ];
      defaultText = literalExpression "config.age.identityPaths";
      description = ''
        Colon-joinable list of age identity file paths used to decrypt
        DNS-related agenix sources at runtime. NixOS-DNS reads the
        files at the listed paths but never imports or computes them
        from a user environment configuration. Point this at whatever
        identity file the operator wants (e.g. the host SSH key, or
        a path that another tool happens to provision).
      '';
    };

    identityPathsEnv = mkOption {
      type = types.str;
      default = "CANIX_DNS_AGE_IDENTITIES";
      description = ''
        Environment variable name through which `identityPaths` is
        exported to runtime tools (rage, octodns-sync wrappers).
        Defaults to the name canix-toolbelt already uses so the
        existing operator-facing surface is preserved.
      '';
    };

    cloudflareToken = {
      secretPath = mkOption {
        type = types.nullOr types.path;
        default = null;
        example = literalExpression "config.age.secrets.cloudflare-token.path";
        description = "Runtime-mounted path of the Cloudflare API token (typically the agenix-mounted file).";
      };
      agenixFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        example = literalExpression "config.age.secrets.cloudflare-token.rekeyFile";
        description = "Encrypted source file for the Cloudflare API token. Used as a decryptable fallback when secretPath is not mounted.";
      };
      envName = mkOption {
        type = types.str;
        default = "CLOUDFLARE_API_TOKEN";
        description = "Environment variable exposed to octoDNS for Cloudflare authentication.";
      };
    };

    records = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            name = mkOption {
              type = types.str;
              description = "Record owner name relative to its zone, or @ for the apex.";
            };
            type = mkOption {
              type = types.str;
              description = "Record type (uppercased by the substitution layer).";
            };
            secretPath = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = "Runtime path of the secret value for this record.";
            };
            agenixFile = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = "Encrypted source file for the secret value of this record.";
            };
          };
        }
      );
      default = [ ];
      description = "Per-record secret-bearing records. Phase 02 wires the substitution against this list.";
    };

    workstationDecryption.enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        When true, the operator-facing planner tools may decrypt
        agenix sources locally using `identityPaths`. Off by default
        -- canix's current policy is host-only decryption (SSH to the
        reconciler host).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          (config.age.rekey.masterIdentities or [ ]) != [ ] || (config.age.rekey.storageMode or null) != null;
        message = ''
          services.canixDns.agenix is enabled but the consuming flake
          has not configured age.rekey.masterIdentities or
          age.rekey.storageMode. NixOS-DNS does not own those values
          -- set them in your top-level NixOS config (canix users:
          see root/modules/config/age.nix).
        '';
      }
      {
        assertion =
          cfg.cloudflareToken.secretPath != null
          || cfg.cloudflareToken.agenixFile != null
          ||
            cfg.cloudflareToken == {
              secretPath = null;
              agenixFile = null;
              envName = cfg.cloudflareToken.envName;
            };
        message = ''
          services.canixDns.agenix.cloudflareToken: set either
          secretPath (mounted) or agenixFile (decryptable source),
          or leave both null if no Cloudflare token is needed.
        '';
      }
    ];
  };
}
