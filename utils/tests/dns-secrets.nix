{
  self,
  lib,
  utils,
}:
let
  evalDnsSecrets =
    configuration:
    lib.evalModules {
      modules = [
        {
          options.assertions = lib.mkOption {
            type = lib.types.listOf lib.types.attrs;
            default = [ ];
          };
        }
        self.nixosModules.dns-secrets
        configuration
      ];
    };
in
{
  testMissingRekeyMasterIdentitiesAssertion = {
    expr =
      let
        result = evalDnsSecrets {
          services.canixDns.agenix.enable = true;
        };
        failedAssertions = builtins.filter (assertion: !assertion.assertion) result.config.assertions;
      in
      lib.any (assertion: lib.hasInfix "masterIdentities" assertion.message) failedAssertions;
    expected = true;
  };
}
