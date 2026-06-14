{
  description = "A flake providing Nix/OS dns utilities";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-compat.url = "github:edolstra/flake-compat";
    flake-compat.flake = false;
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    plinth = {
      url = "git+https://codeberg.org/caniko/plinth.git?ref=refs/heads/trunk";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-compat,
      flake-parts,
      plinth,
      systems,
      treefmt-nix,
    }:
    let
      eachSystem = f: nixpkgs.lib.genAttrs (import systems) (system: f nixpkgs.legacyPackages.${system});
      treefmtEval = eachSystem (pkgs: treefmt-nix.lib.evalModule pkgs ./treefmt.nix);
      testFiles = nixpkgs.lib.filterAttrs (
        name: type: type == "regular" && nixpkgs.lib.hasSuffix ".nix" name
      ) (builtins.readDir ./utils/tests);
      testSuites = nixpkgs.lib.mapAttrs' (
        name: _:
        let
          testFile = import "${./utils}/tests/${name}";
          args = {
            inherit self;
            inherit (nixpkgs) lib;
            inherit (self) utils;
            inherit flake-parts;
          };
        in
        nixpkgs.lib.nameValuePair (nixpkgs.lib.removeSuffix ".nix" name) (
          testFile (builtins.intersectAttrs (builtins.functionArgs testFile) args)
        )
      ) testFiles;
      checkedTests = builtins.deepSeq (nixpkgs.lib.mapAttrsRecursiveCond
        (value: !(builtins.isAttrs value && value ? expr && value ? expected))
        (
          path: test:
          if test.expr == test.expected then
            true
          else
            throw "test ${nixpkgs.lib.concatStringsSep "." path} failed"
        )
        testSuites
      ) true;
    in
    {
      nixosModules = rec {
        dns = import ./modules/nixos.nix { inherit (self) utils; };
        default = dns;
      };
      utils = import ./utils { inherit (nixpkgs) lib; };
      lib =
        pkgs:
        import ./lib.nix {
          inherit pkgs;
          inherit (nixpkgs) lib;
          inherit (self) utils;
        };
      # __unfix__ and extend are filtered because of the fix point stuff. generate is filtered because it needs special architecture dependent treatment.
      tests = testSuites;
      devShells = eachSystem (pkgs: {
        default = pkgs.mkShell {
          buildInputs = with pkgs; [
            bind
            glow
            mdbook
            nix-unit
            nixdoc
            statix
            nixfmt
          ];
        };
      });
      packages = eachSystem (pkgs: {
        docs = import ./docs {
          inherit (self) utils;
          inherit (pkgs) lib;
          inherit pkgs;
        };
        website = plinth.lib.${pkgs.system}.mkProjectSite {
          pname = "nixos-dns-website";
          domain = "nixos-dns.tartanoglu.com";
          configPath = ./website/plinth-project.toml;
          docsPackage = self.packages.${pkgs.system}.docs;
        };
        site = self.packages.${pkgs.system}.website;
        tests = pkgs.runCommand "nixos-dns-tests" { } ''
          ${if checkedTests then "true" else "false"}
          touch $out
        '';
      });
      apps = eachSystem (pkgs: {
        deploy-pages = plinth.lib.${pkgs.system}.mkDeployPagesApp {
          domain = "nixos-dns.tartanoglu.com";
        };
      });
      formatter = eachSystem (pkgs: treefmtEval.${pkgs.system}.config.build.wrapper);
      templates = {
        default = {
          path = ./example;
          description = "A simple Nix/OS dns example";
          welcomeText = ''
            A simple Nix/OS dns example
          '';
        };
      };
    };
}
