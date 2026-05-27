{ lib, utils }:
let
  fakePackage = name: {
    inherit name;
    outPath = "/nix/store/00000000000000000000000000000000-${name}";
  };

  fakeDerivation =
    name:
    {
      text ? "",
    }:
    {
      inherit name text;
      type = "derivation";
      outPath = "/nix/store/11111111111111111111111111111111-${name}";
    };

  fakePkgs = {
    writeText = name: _content: "/nix/store/22222222222222222222222222222222-${name}";
    writeShellScriptBin = name: text: fakeDerivation name { inherit text; };
    writeShellScript = name: text: fakeDerivation name { inherit text; };
    python3 = fakePackage "python3";
    rage = fakePackage "rage";
    coreutils = fakePackage "coreutils";
    octodns = (fakePackage "octodns") // {
      withProviders = _: fakePackage "octodns-with-providers";
    };
    octodns-providers.cloudflare = fakePackage "octodns-provider-cloudflare";
  };

  substitutionScript = (fakeDerivation "cloudflare-octodns-substitute" { }) // {
    substituteDnsSecrets = "/nix/store/33333333333333333333333333333333-cloudflare-octodns-substitute-secrets.py";
  };

  mkWrapper =
    cache:
    utils.cloudflare.mkSyncWrapper fakePkgs {
      inherit cache substitutionScript;
      cloudflareToken = {
        secretPath = "/run/agenix/cloudflare-token";
        agenixFile = "/path/to/cloudflare-token.age";
      };
      extraEnvIdentities = [ "/etc/ssh/ssh_host_ed25519_key" ];
    };

  enabledWrapperText =
    (mkWrapper {
      enable = true;
      dir = "/tmp/nixos-dns-cache";
    }).text;

  substituteScriptText = builtins.readFile ../cloudflare-substitute-secrets.py;
in
{
  # Runtime cache-hit/miss and atomic-write behavior need an integration test;
  # these eval tests only cover the opt-in API and generated wrapper shape.
  testMkSyncWrapperCacheDisabledReturnsDerivation = {
    expr = lib.isDerivation (mkWrapper {
      enable = false;
    });
    expected = true;
  };

  testMkSyncWrapperCacheEnabledReturnsDerivation = {
    expr = lib.isDerivation (mkWrapper {
      enable = true;
      dir = "/tmp/nixos-dns-cache";
    });
    expected = true;
  };

  testMkSyncWrapperCacheEnabledRequiresDir = {
    expr =
      let
        result = builtins.tryEval (builtins.deepSeq (mkWrapper { enable = true; }) true);
      in
      result.success;
    expected = false;
  };

  testMkSyncWrapperCacheEnabledRejectsStoreDir = {
    expr =
      let
        result = builtins.tryEval (
          builtins.deepSeq (mkWrapper {
            enable = true;
            dir = "/nix/store/00000000000000000000000000000000-cache";
          }) true
        );
      in
      result.success;
    expected = false;
  };

  testMkSyncWrapperCacheDisabledOmitsCacheEnv = {
    expr = lib.hasInfix "CANIX_DNS_DECRYPT_CACHE_DIR" (mkWrapper { enable = false; }).text;
    expected = false;
  };

  testMkSyncWrapperCacheEnabledExportsCacheEnv = {
    expr = lib.hasInfix "CANIX_DNS_DECRYPT_CACHE_DIR" enabledWrapperText;
    expected = true;
  };

  testMkSyncWrapperCacheEnabledHashesCiphertext = {
    expr = lib.hasInfix "sha256sum \"$encrypted_file\"" enabledWrapperText;
    expected = true;
  };

  testMkSyncWrapperCacheEnabledEnforcesDirPerms = {
    expr = lib.hasInfix "chmod 0700 \"$cache_dir\"" enabledWrapperText;
    expected = true;
  };

  testMkSyncWrapperCacheEnabledEnforcesFilePerms = {
    expr = lib.hasInfix "chmod 0600 \"$tmp\"" enabledWrapperText;
    expected = true;
  };

  testMkSyncWrapperCacheEnabledUsesAtomicRename = {
    expr = lib.hasInfix "mv -f \"$tmp\" \"$cache_file\"" enabledWrapperText;
    expected = true;
  };

  testSubstitutionScriptCacheHashesCiphertext = {
    expr = lib.hasInfix "hashlib.sha256()" substituteScriptText;
    expected = true;
  };

  testSubstitutionScriptCacheEnforcesDirPerms = {
    expr = lib.hasInfix "os.chmod(cache_dir, 0o700)" substituteScriptText;
    expected = true;
  };

  testSubstitutionScriptCacheEnforcesFilePerms = {
    expr = lib.hasInfix "os.fchmod(fd, 0o600)" substituteScriptText;
    expected = true;
  };

  testSubstitutionScriptCacheUsesAtomicReplace = {
    expr = lib.hasInfix "os.replace(tmp_path, cache_file)" substituteScriptText;
    expected = true;
  };
}
