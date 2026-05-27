{
  self,
  lib,
  flake-parts,
  agenix-rekey,
}:
let
  fakeSelf = {
    inherit (self) outPath;
    nixosConfigurations = {
      alpha-real = { };
      beta-test = { };
      gamma-real = { };
    };
  };

  eval =
    flake-parts.lib.evalFlakeModule
      {
        inputs = {
          self = fakeSelf;
          inherit flake-parts agenix-rekey;
        };
        self = fakeSelf;
      }
      {
        imports = [
          agenix-rekey.flakeModule
          self.flakeModule
        ];

        systems = [ "x86_64-linux" ];

        perSystem =
          { lib, ... }:
          {
            services.canixDns.agenix-rekey = {
              enable = true;
              include = name: lib.hasSuffix "-real" name;
            };
          };
      };

  config = eval.config.allSystems.x86_64-linux;
in
{
  testCollectHomeManagerConfigurationsDefaultsFalse = {
    expr = config.agenix-rekey.collectHomeManagerConfigurations;
    expected = false;
  };

  testIncludePredicateFiltersNixosConfigurations = {
    expr = lib.attrNames config.agenix-rekey.nixosConfigurations;
    expected = [
      "alpha-real"
      "gamma-real"
    ];
  };
}
