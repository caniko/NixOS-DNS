{
  flake-parts-lib,
  lib,
  self,
  ...
}:
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { config, ... }:
    let
      cfg = config.services.canixDns.agenix-rekey;
    in
    {
      options.services.canixDns.agenix-rekey = {
        enable = lib.mkEnableOption "auto-wiring agenix-rekey to self.nixosConfigurations for DNS-related secrets";

        include = lib.mkOption {
          type = lib.types.functionTo lib.types.bool;
          default = _: true;
          description = "Predicate `name: bool` filtering nixosConfigurations to include.";
        };

        collectHomeManagerConfigurations = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Forwarded to agenix-rekey. Defaults to false: NixOS-DNS
            does not assume Home Manager is present and never reads
            from HM configurations on the consumer's behalf. Flip to
            true only if the consumer explicitly wants its HM-level
            age secrets enrolled by this flakeModule.
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        agenix-rekey = {
          inherit (cfg) collectHomeManagerConfigurations;
          nixosConfigurations = lib.filterAttrs (name: _: cfg.include name) self.nixosConfigurations;
        };
      };
    }
  );
}
