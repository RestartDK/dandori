{
  description = "Dandori web client and calendar API";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/ff8c1669a92f2e940794464130164ea73ed8c9a6";
  inputs.bun2nix.url = "github:nix-community/bun2nix/0f2a1f0b6f42cebe3b149bf62d38754c5e0e9729";
  inputs.bun2nix.inputs.nixpkgs.follows = "nixpkgs";

  outputs =
    { nixpkgs, bun2nix, ... }:
    let
      system = "x86_64-linux";
      b2n = bun2nix.packages.${system}.default;
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (pkgs) lib;
      source =
        paths:
        lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions paths;
        };
      manifests = [
        ./bun.lock
        ./bunfig.toml
        ./package.json
        ./apps/server/package.json
        ./apps/web/package.json
        ./packages/auth/package.json
        ./packages/config/package.json
        ./packages/db/package.json
        ./packages/env/package.json
      ];
      dependencies = b2n.fetchBunDeps {
        # Bun links the local workspaces from src, not from the registry cache.
        bunNix =
          { fetchurl, ... }:
          lib.filterAttrs (_: dep: dep != null) (
            pkgs.callPackage ./bun.nix {
              inherit fetchurl;
              copyPathToStore = _: null;
            }
          );
      };
      code = lib.fileset.fileFilter (file: file.hasExt "ts" || file.hasExt "tsx" || file.hasExt "css");
      shared = [
        ./packages/config/tsconfig.base.json
        (code ./packages/env/src)
        ./packages/env/tsconfig.json
      ];
      workspace = paths: {
        src = source (manifests ++ shared ++ paths);
        nativeBuildInputs = [
          b2n.hook
          pkgs.makeWrapper
        ];
        bunDeps = dependencies;
        bunInstallFlags = [
          "--offline"
          "--frozen-lockfile"
          "--backend=copyfile"
        ];
        dontRunLifecycleScripts = true;
      };
    in
    {
      formatter.${system} = pkgs.nixfmt-tree;

      packages.${system} = {
        bun2nix = b2n;
        web = pkgs.stdenvNoCC.mkDerivation (
          (workspace [
            ./apps/web/index.html
            ./apps/web/public/favicon.svg
            (code ./apps/web/src)
            ./apps/web/tsconfig.json
            ./apps/web/vite.config.ts
          ])
          // {
            name = "dandori-web";
            VITE_SERVER_URL = "https://api.dandori.danielkumlin.com";
            buildPhase = ''
              (cd apps/web && bun --bun run build)
            '';
            installPhase = ''
              test -s apps/web/dist/index.html
              mv apps/web/dist "$out"
            '';
          }
        );

        server = pkgs.stdenvNoCC.mkDerivation (
          (workspace [
            (code ./apps/server/src)
            ./apps/server/tsconfig.json
            (code ./packages/auth/src)
            ./packages/auth/tsconfig.json
            (code ./packages/db/src)
            ./packages/db/tsconfig.json
            (lib.fileset.fileFilter (file: file.hasExt "sql") ./packages/db/src/migrations)
            ./packages/db/src/migrations/meta/_journal.json
          ])
          // {
            name = "dandori-server";
            meta.mainProgram = "server";
            buildPhase = ''
              pushd apps/server
              substituteInPlace src/index.ts --replace-fail '.listen(env.PORT)' \
                '.listen({ hostname: "127.0.0.1", port: Number(env.PORT) })'

              # Preserve the db:migrate prerequisite of Turbo's server#start.
              cat > start.ts <<'EOF'
              import { db } from "@dandori-ai/db";
              import { migrate } from "drizzle-orm/node-postgres/migrator";
              await migrate(db, { migrationsFolder: import.meta.dir + "/migrations" });
              await import("./src/index");
              EOF
              bun build start.ts --target=bun --env=disable --outfile=server.js
              popd
            '';
            installPhase = ''
              install -Dm644 apps/server/server.js "$out/lib/server.js"
              cp -R packages/db/src/migrations "$out/lib/"
              makeWrapper ${lib.getExe pkgs.bun} "$out/bin/server" \
                --set NODE_ENV production \
                --add-flags "--no-install --no-env-file $out/lib/server.js"
            '';
          }
        );
      };
    };
}
