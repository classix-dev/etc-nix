{
  description = "etc-nix — reusable ETC client builds + replay/devnet experiment tooling (agnostic)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    # mkReplay/mkDevnet stage secrets via sops-nix on the target; disko partitions it.
    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    # Retc needs rustc >= 1.96 (nixos-25.11 ships 1.91): pinned toolchain for pkgs/retc.nix.
    rust-overlay.url = "github:oxalica/rust-overlay";
    rust-overlay.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      sops-nix,
      treefmt-nix,
      ...
    }@inputs:
    let
      devSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs devSystems (s: f nixpkgs.legacyPackages.${s});

      # rustPlatform on the pinned toolchain Retc requires; pass it to pkgs/retc.nix.
      mkRustPlatform =
        pkgs:
        let
          toolchain = (pkgs.extend inputs.rust-overlay.overlays.default).rust-bin.stable."1.96.0".minimal;
        in
        pkgs.makeRustPlatform {
          cargo = toolchain;
          rustc = toolchain;
        };

      # Client REFERENCE builds the tool ships (explicit versions; the builders have no default).
      # A consumer that wants a different ref calls pkgs/<client>.nix with it (via lib.mkReplay /
      # the templates) or overrides these.
      clientPkgs = pkgs: {
        core-geth-bin = pkgs.callPackage ./pkgs/core-geth-bin.nix {
          version = "1.12.22";
          hash = "sha256-4SKjRwGGydMqTeHsfURNNpLf1FFnMql/gHgfysSAqT4=";
        };
        getc-bin = pkgs.callPackage ./pkgs/getc-bin.nix {
          version = "1.17.4-etc.1";
          gitCommit = "8c438c8f";
          hash = "sha256-rTtv04Eu58rph9XtBjdtnwNoIdSgyouBAO69PM5Edu8=";
        };
        nethermind-etc-bin = pkgs.callPackage ./pkgs/nethermind-etc-bin.nix {
          version = "1.38.1.1";
          hash = "sha256-9HEDH0zrojxSkXXW6VztarMPESlvNbXcypKwoabNZc4=";
        };
        besu-etc-bin = pkgs.callPackage ./pkgs/besu-etc-bin.nix {
          tag = "26.6.1-etc";
          hash = "sha256-DvLCSqVZrR+nz6+OyUkheyIOSELywztnUvcCrATqA4w=";
        };
        fukuii-bin = pkgs.callPackage ./pkgs/fukuii-bin.nix {
          version = "0.15.0";
          hash = "sha256-QIMri28kjchRnQbi7HNzJMrZ9nH08hZMJuEQmH3iTOM=";
        };
        besu-legacy = pkgs.callPackage ./pkgs/besu-legacy.nix {
          version = "25.11.0";
          hash = "sha256-04Uzu0wC3RNj3fSFUroqyqv57H2v3iCDk7Q62/63CUY=";
        };
        etc-getwork-miner = pkgs.callPackage ./pkgs/etc-getwork-miner { };
      };

      # The agnostic factories. No archive/telemetry baked in here — the caller passes `endpoint`
      # (its own S3/R2) and, optionally, `influxUrl`.
      mkReplay =
        {
          client,
          network,
          packagePath,
          packageArgs ? { },
          endpoint,
          eraBucket ? null,
          influxUrl ? "",
          sshKeys ? [ ], # authorized keys for the box's admin account (base.nix); consumer-supplied
        }:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs sshKeys;
            replayTarget = {
              inherit
                client
                network
                packagePath
                packageArgs
                endpoint
                eraBucket
                influxUrl
                ;
            };
          };
          modules = [
            sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            ./hosts/replay
          ];
        };

      mkDevnet =
        {
          networkName,
          chainId,
          networkId ? chainId,
          genesisHash,
          minerEnode,
          meshPublicKeys,
          sshKeys ? [ ], # authorized keys for the box's admin account (base.nix); consumer-supplied
        }:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs sshKeys;
            devnetTarget = {
              inherit
                networkName
                chainId
                networkId
                genesisHash
                minerEnode
                meshPublicKeys
                ;
            };
          };
          modules = [
            sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            ./hosts/devnet
          ];
        };

      treefmtFor =
        pkgs:
        treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";
          programs.nixfmt.enable = true;
          programs.statix.enable = true;
          programs.deadnix.enable = true;
        };
    in
    {
      # ── the tool's public API ──────────────────────────────────────────────────────────
      lib = { inherit mkReplay mkDevnet mkRustPlatform; };

      nixosModules = {
        coreGeth = ./modules/clients/core-geth.nix;
        nethermind = ./modules/clients/nethermind.nix;
        besu = ./modules/clients/besu.nix;
        retc = ./modules/clients/retc.nix;
        fukuii = ./modules/clients/fukuii.nix;
        consensusReplay = ./modules/validation/consensus-replay.nix;
        era1Export = ./modules/archive/era1-export.nix;
        devnetMesh = ./modules/devnet/mesh.nix;
        devnetNetnsMesh = ./modules/devnet/netns-mesh.nix;
        spamoor = ./modules/devnet/spamoor.nix;
        ethNetstats = ./modules/monitoring/eth-netstats.nix;
        ethstatsHashrateProxy = ./modules/monitoring/ethstats-hashrate-proxy.nix;
      };

      # Example instances — how a consumer calls the factories, and a build smoke-test for CI.
      nixosConfigurations.example-replay = mkReplay {
        client = "core-geth";
        network = "classic";
        packagePath = ./pkgs/core-geth-bin.nix;
        packageArgs = {
          version = "1.12.22";
          hash = "sha256-4SKjRwGGydMqTeHsfURNNpLf1FFnMql/gHgfysSAqT4=";
        };
        endpoint = "https://s3.example.org";
      };
      nixosConfigurations.example-devnet = mkDevnet {
        networkName = "example";
        chainId = 133761;
        genesisHash = "0x12cc331b39571efd31c02c73e2eda6a5fb691aedbb68120ef8b1629b93024cd9";
        minerEnode = "enode://0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000@10.99.0.11:30303";
        meshPublicKeys = {
          miner = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
          nethermind = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
          getc = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
          besu = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
        };
      };

      packages = forAllSystems clientPkgs;
      overlays.default = final: _prev: clientPkgs final;

      templates.replay = {
        path = ./templates/replay;
        description = "ETC consensus-replay experiment";
      };
      templates.devnet = {
        path = ./templates/devnet;
        description = "ETC devnet from block 0";
      };
      templates.default = self.templates.replay;

      formatter = forAllSystems (pkgs: (treefmtFor pkgs).config.build.wrapper);
      checks = forAllSystems (pkgs: {
        # externalIp renders each client's announce-address flag, and nothing when unset.
        external-ip = import ./tests/external-ip.nix { inherit pkgs nixpkgs self; };
        # Era1 exports: what the script uploads and when it stops the node.
        era1-export = import ./tests/era1-export.nix { inherit pkgs nixpkgs self; };
        formatting = (treefmtFor pkgs).config.build.check self;
        # A mining core-geth keeps its Etchash datasets where the service may write them.
        ethash-dagdir = import ./tests/ethash-dagdir.nix { inherit pkgs nixpkgs self; };
        # The flags each module renders per client version, at evaluation time.
        client-versions = import ./tests/client-versions.nix { inherit pkgs nixpkgs self; };
        # nodekeyFile: the node's p2p key from a file in Retc, Nethermind and Besu.
        nodekey-file = import ./tests/nodekey-file.nix { inherit pkgs nixpkgs self; };
        # A private chain's genesis reaches the box, and a failed init stops core-geth.
        private-chain = import ./tests/private-chain.nix { inherit pkgs nixpkgs self; };
      });
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.nixfmt-rfc-style
            pkgs.statix
            pkgs.deadnix
          ];
        };
      });
    };
}
