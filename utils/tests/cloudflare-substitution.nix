{ lib, utils }:
let
  fakePackage = name: {
    inherit name;
    outPath = "/nix/store/00000000000000000000000000000000-${name}";
  };

  fakeDerivation = name: {
    inherit name;
    type = "derivation";
    outPath = "/nix/store/11111111111111111111111111111111-${name}";
  };

  fakePkgs = {
    writeText = name: _content: "/nix/store/22222222222222222222222222222222-${name}";
    writeShellScriptBin = name: _text: fakeDerivation name;
    writeShellScript = name: _text: fakeDerivation name;
    python3 = fakePackage "python3";
    rage = fakePackage "rage";
    coreutils = fakePackage "coreutils";
    octodns = (fakePackage "octodns") // {
      withProviders = _: fakePackage "octodns-with-providers";
    };
    octodns-providers.cloudflare = fakePackage "octodns-provider-cloudflare";
  };

  fixtureRecord = {
    name = "_brevo-code";
    type = "TXT";
    secretPath = "/run/agenix/dns-email-brevo-code";
    agenixFile = "/path/to/dns-email-brevo-code.age";
  };
in
{
  testSecretPlaceholderDigestStability = {
    expr = utils.cloudflare.secretPlaceholderForRecord fixtureRecord;
    expected = "__CANIX_DNS_SECRET_2518a9fa91a09dc40fc81815c1bf590abace0c8a58990951423e7ee0c42830a3__";
  };

  testMkSubstitutionScriptReturnsDerivation = {
    expr = lib.isDerivation (
      utils.cloudflare.mkSubstitutionScript fakePkgs {
        records = [ fixtureRecord ];
      }
    );
    expected = true;
  };

  testMkSyncWrapperReturnsDerivation = {
    expr = lib.isDerivation (
      utils.cloudflare.mkSyncWrapper fakePkgs {
        substitutionScript = fakeDerivation "cloudflare-octodns-substitute";
        cloudflareToken = {
          secretPath = "/run/agenix/cloudflare-token";
          agenixFile = "/path/to/cloudflare-token.age";
        };
        extraEnvIdentities = [ "/etc/ssh/ssh_host_ed25519_key" ];
      }
    );
    expected = true;
  };
}
