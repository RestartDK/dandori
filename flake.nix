{
  description = "Dandori web client and calendar API";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/ff8c1669a92f2e940794464130164ea73ed8c9a6";

  outputs =
    { nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (pkgs) lib;
      source =
        paths:
        lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions paths;
        };
      manifests = source [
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
      dependencies =
        pkgs.runCommand "dandori-dependencies"
          {
            nativeBuildInputs = [ pkgs.bun ];
            outputHashMode = "recursive";
            outputHash = "sha256-uZHewfQ7WJtZYirC2aX4PNbwsiQiTEh0zj9BgIB0r1M=";
          }
          ''
            export HOME="$TMPDIR"
            cp -R --no-preserve=mode ${manifests} workspace
            cd workspace
            bun install --frozen-lockfile --ignore-scripts --network-concurrency 8
            mv "$PWD" "$out"
          '';
      code = lib.fileset.fileFilter (file: file.hasExt "ts" || file.hasExt "tsx" || file.hasExt "css");
      shared = [
        ./packages/config/tsconfig.base.json
        (code ./packages/env/src)
        ./packages/env/tsconfig.json
      ];
      prepare = paths: ''
        export HOME="$TMPDIR"
        cp -R ${dependencies}/. .
        chmod -R u+w .
        cp -R --no-preserve=mode ${source (shared ++ paths)}/. .
      '';
    in
    {
      formatter.${system} = pkgs.nixfmt-tree;

      packages.${system} = {
        web =
          pkgs.runCommand "dandori-web"
            {
              nativeBuildInputs = [ pkgs.nodejs ];
              VITE_SERVER_URL = "https://api.dandori.danielkumlin.com";
            }
            ''
              ${prepare [
                ./apps/web/index.html
                ./apps/web/public/favicon.svg
                (code ./apps/web/src)
                ./apps/web/tsconfig.json
                ./apps/web/vite.config.ts
              ]}
              cd apps/web
              node node_modules/.bin/vite build
              mv dist "$out"
            '';

        server =
          pkgs.runCommand "dandori-server"
            {
              nativeBuildInputs = [
                pkgs.bun
                pkgs.makeWrapper
              ];
              meta.mainProgram = "server";
            }
            ''
              ${prepare [
                (code ./apps/server/src)
                ./apps/server/tsconfig.json
                (code ./packages/auth/src)
                ./packages/auth/tsconfig.json
                (code ./packages/db/src)
                ./packages/db/tsconfig.json
                (lib.fileset.fileFilter (file: file.hasExt "sql") ./packages/db/src/migrations)
                ./packages/db/src/migrations/meta/_journal.json
              ]}
              mkdir -p "$out/lib"
              cp -R packages/db/src/migrations "$out/lib/"
              cd apps/server
              substituteInPlace src/index.ts --replace-fail '.listen(env.PORT)' \
                '.listen({ hostname: "127.0.0.1", port: Number(env.PORT) })'

              # Preserve the db:migrate prerequisite of Turbo's server#start.
              cat > start.ts <<'EOF'
              import { db } from "@dandori-ai/db";
              import { migrate } from "drizzle-orm/node-postgres/migrator";
              await migrate(db, { migrationsFolder: import.meta.dir + "/migrations" });
              await import("./src/index");
              EOF
              bun build start.ts --target=bun --outfile="$out/lib/server.js"
              makeWrapper ${lib.getExe pkgs.bun} "$out/bin/server" \
                --set NODE_ENV production \
                --add-flags "--no-install --no-env-file $out/lib/server.js"
            '';
      };
    };
}
