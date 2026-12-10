{
  description = "Telemachus — self-hosted, privacy-first, Racket-first platform for AI tools & apps";

  # One input. The deterministic-deps tenet applied to the toolchain: the pin lives
  # in flake.lock, not in a channel, and there is no second package manager to
  # reconcile. nixpkgs' full `racket` bundles web-server, db, rackunit, net and
  # json, so the dependency closure for the whole platform is one package.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAll (pkgs: rec {
        telemachus = pkgs.callPackage ./nix/telemachus.nix {
          # not a top-level attribute, so callPackage cannot find it by name
          weasyprint = pkgs.python3Packages.weasyprint;
          # `self.rev` exists only for a CLEAN tree; a dirty one has
          # `dirtyRev` and a build from it is not a revision anybody can
          # check out, so it reports "dev" rather than a near-miss.
          commit = self.rev or "dev";
        };
        default = telemachus;
      } // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        # The OCI image (issue #89) — Linux only, because an image's contents are
        # Linux store paths. On a Mac, build it on a Linux host (or a remote
        # builder); `nix build .#container` there produces the same bytes.
        container = import ./nix/container.nix {
          inherit pkgs;
          telemachus = pkgs.callPackage ./nix/telemachus.nix {
          # not a top-level attribute, so callPackage cannot find it by name
          weasyprint = pkgs.python3Packages.weasyprint;
          commit = self.rev or "dev";
        };
          # the image TAG, the org.opencontainers.image.version label and the
          # SBOM component's version all come from this, so it is read from the
          # one home rather than written again (#227).
          version = pkgs.lib.removeSuffix "\n"
            (builtins.readFile ./refimpl/racketmaximus/VERSION);
        };
      });

      apps = forAll (pkgs:
        let tm = self.packages.${pkgs.stdenv.hostPlatform.system}.telemachus;
        in {
          default = { type = "app"; program = "${tm}/bin/telemachus-server"; };
          telemachus-server = { type = "app"; program = "${tm}/bin/telemachus-server"; };
          telemachus-localize = { type = "app"; program = "${tm}/bin/telemachus-localize"; };
        });

      # `nix develop` replaces the brew + PATH + PLTCOLLECTS preamble entirely.
      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            racket          # 9.3 CS — the version the project develops against
            sqlite          # the default backend, plus its CLI for poking at a DB
            postgresql      # the OTHER dialect: migrations must pass on both
            openssl         # TMACH_TLS=1 shells out to it for a self-signed cert
            tzdata          # #137: the IANA zone database; TZDIR below points at it
            poppler-utils   # pdftotext — PDF text extraction for the search index (slice 54);
                            # ALSO pdftoppm, which is how the OCR extractor renders a
                            # scanned PDF's pages to images (issue #92). One dependency
                            # covering both is why ocrmypdf is not here: it would add a
                            # Python application to do what two pinned binaries already do.
            tesseract       # the OCR engine (issue #92). The nixpkgs build bundles 129
                            # language files, so #92's "at least eng, spa" needs no
                            # override — `tesseract --list-langs` is the authority.
                            # Found with find-executable-path at CALL time (DWF-6), so a
                            # box without it boots and every other format still reads.
            curl python3    # every demo script uses both
            awscli2         # test/s3-smoke.sh drives the REAL client (issue #25) — the
                            # endpoint was built against aws-cli requests captured on
                            # the wire, so a mock would not prove the same thing
            nodejs_24       # the Playwright e2e tours (browser NOT included — see below)
            tectonic        # the developer e-book: docs/book/*.tex -> PDF (fetches TeX packages on first run)
            pandoc          # …and the same source -> a single-page HTML e-book
            pdfcpu          # #88 req 2: `form list --json` and `form fill` — AcroForm
                            # discovery and filling. Its export JSON already carries
                            # every field's kind, value and options, so nothing has
                            # to be composed in FDF.
            qpdf            # …and the flatten half, which pdfcpu 0.15 does not have:
                            # `--generate-appearances --flatten-annotations=all`
                            # draws the filled fields into the page content.
            python3Packages.weasyprint
                            # #88 req 1: the HTML/CSS paged-media PDF engine —
                            # @page margins, running headers, "Page X of Y" and
                            # `--pdf-variant pdf/a-2b`, none of which Chromium
                            # headless implements. It runs NO JavaScript, which
                            # for an operator- or customer-authored template is
                            # the property worth having. The reasoning, with the
                            # measurements, is in domain/repo/htmlpdf.rkt.
            # The book's CJK editions. xeCJK resolves these BY NAME through
            # fontconfig, so the packages alone are not enough — FONTCONFIG_FILE
            # below is what makes them findable. CLAUDE.md and TRANSLATING.md both
            # said these were in the devShell while they were not, so `build.sh ja`
            # died with `The font "Noto Serif CJK JP" cannot be found` on any box
            # that had not installed them by hand.
            # STATIC faces, not the default variable-font collections: nixpkgs now
            # ships `NotoSerifCJK-VF.otf.ttc`, and XeTeX resolves neither the family
            # name nor a face index inside one, so the build died on a font that
            # fontconfig could see perfectly well.
            noto-fonts-cjk-serif-static
            noto-fonts-cjk-sans-static
            jq
          ];
          shellHook = ''
            # xeCJK asks fontconfig for "Noto Serif CJK JP" by name, and a bare
            # `nix develop` inherits whatever fontconfig the host happens to have —
            # which on a machine with no system-wide Noto CJK is a config that
            # cannot see the packages above. This pins a config that can.
            export FONTCONFIG_FILE="${pkgs.makeFontsConf {
              fontDirectories = [ pkgs.noto-fonts-cjk-serif-static pkgs.noto-fonts-cjk-sans-static ];
            }}"
            # #137: the zone database, so a devShell resolves zones identically to
            # a packaged install. macOS HAS /usr/share/zoneinfo and Linux usually
            # does, which is exactly why this is pinned: the fallback would hide a
            # missing dependency on every developer's box and surface it only in
            # the container, which has neither zoneinfo nor a shell to look with.
            export TZDIR="${pkgs.tzdata}/share/zoneinfo"
            # The single most-repeated line in CLAUDE.md, now automatic. pkgs/{cli-kit,
            # db-kit,web-kit} must win over any linked copies from the old Odysseus tree.
            export PLTCOLLECTS="$PWD/refimpl/racketmaximus/pkgs:"
            # A machine working on a DOWNSTREAM plugin needs that plugin's own
            # collections on PLTCOLLECTS, and its path belongs to nobody else. So
            # source an optional, gitignored .env.local AFTER the line above, which
            # lets it append rather than replace. No file, no effect — see
            # .env.local.example.
            [ -f "$PWD/.env.local" ] && . "$PWD/.env.local"
            echo "telemachus devShell — racket $(racket --version | grep -oE '[0-9]+\.[0-9]+' | head -1), PLTCOLLECTS set"
            [ -f "$PWD/.env.local" ] && echo "  .env.local sourced"
            echo "  cd refimpl/racketmaximus && raco make server/main.rkt"
          '';
        };

        # `nix develop .#voice` — the speech engines the voice-agent recipes
        # use (docs/ops/voice-engines.md). A SEPARATE shell on purpose: these
        # are services a deployer runs beside the platform, like ollama, and
        # nothing in the build, the unit suite or the image depends on them.
        # Piper is an application in nixpkgs, so `toPythonModule` is what lets
        # deploy/voice/piper-openai.py import it and keep a voice loaded.
        #
        # Kokoro needs spaCy's English model and, for Japanese, misaki's front end
        # (fugashi, jaconv and mojimoji, the last not in nixpkgs; pyopenjtalk
        # comes with Piper, as pyopenjtalk-plus, and a second copy collides).
        # Without the spaCy model misaki tries to pip-install it at run time.
        #
        # MLX Whisper is Apple Silicon only, and its MLX comes from Apple's wheels
        # (nix/voice/mlx-wheel.nix): nixpkgs' mlx is built without Metal and runs
        # on the CPU. That wheel is for one Python version (cp314); when nixpkgs
        # moves python3 on, its import check is what fails.
        voice =
          let
            appleSilicon = pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64;
          in pkgs.mkShell {
            packages = [
              # On Linux the plain build is CPU-only; the Vulkan one reaches an
              # NVIDIA or AMD card, is in the binary cache and needs no unfree
              # licence (CUDA would need both a compile and allowUnfree). On a
              # non-NixOS host the loader cannot find the distribution's driver by
              # itself; scripts/stage-voice.sh hands it one (docs/ops/voice-engines.md).
              (if pkgs.stdenv.hostPlatform.isLinux then pkgs.whisper-cpp-vulkan else pkgs.whisper-cpp)
              pkgs.ffmpeg
              (pkgs.python3.withPackages (ps:
                let
                  mlx = ps.callPackage ./nix/voice/mlx-wheel.nix { };
                in [
                  (ps.toPythonModule pkgs.piper-tts)
                  ps.kokoro
                  ps.spacy-models.en_core_web_sm
                  ps.fugashi
                  ps.unidic-lite
                  ps.jaconv
                  (ps.callPackage ./nix/voice/mojimoji.nix { })
                ] ++ pkgs.lib.optionals appleSilicon [
                  mlx
                  (ps.callPackage ./nix/voice/mlx-whisper.nix { inherit mlx; })
                ]))
            ];
          };
      });

      # `nix flake check` — the unit suite runs inside the package build (doCheck),
      # so it is covered by `nix build`; this adds the HTTP smoke, which binds a port
      # on loopback (the sandbox gives one) and needs the zone database.
      #
      # TZDIR IS NOT OPTIONAL HERE. The packaged server reads it (`--set-default TZDIR`
      # in the wrapper), and a build without it finds no zoneinfo at all, so the timezone
      # group fails with "Europe/London is not a timezone this instance has data for" —
      # a sandbox gap that reads exactly like a product bug. Found 2026-11-15.
      checks = forAll (pkgs:
        let system = pkgs.stdenv.hostPlatform.system; in {
          package = self.packages.${system}.telemachus;
          smoke = pkgs.runCommand "telemachus-smoke"
            {
              # poppler is not optional: the packaged server's wrapper puts `pdftotext` on
              # PATH (`lib.makeBinPath` in nix/telemachus.nix), and this check runs the
              # source directly, so the indexing workflow failed with "pdftotext is not
              # installed" — a missing tool, not a broken extractor.
              nativeBuildInputs = [ pkgs.racket pkgs.curl pkgs.python3 pkgs.bash pkgs.poppler-utils ];
              TZDIR = "${pkgs.tzdata}/share/zoneinfo";
            }
            ''
              cp -r ${./refimpl/racketmaximus} src && chmod -R +w src && cd src
              # PORT IS THE SCRIPT'S OWN DEFAULT, and every other number around it is taken.
              # `test/server-smoke.sh` runs fixture servers on 8898 (feed), 8899 (webhook),
              # 8903 (Matrix) and 8929, each on loopback; the app on 8898 made the feed's
              # fixture unreachable and the app on 8899 made every webhook POST land on the
              # app's own handler, so assertions in blocks with nothing to do with either
              # failed. The script warns about exactly this at its Matrix block.
              export HOME=$TMPDIR PLTCOLLECTS="$PWD/pkgs:" PORT=8835
              raco make -j $NIX_BUILD_CORES server/main.rkt
              bash test/server-smoke.sh
              touch $out
            '';
        });

      formatter = forAll (pkgs: pkgs.nixpkgs-fmt);
    };
}
