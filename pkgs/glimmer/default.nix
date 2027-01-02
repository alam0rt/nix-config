{
  stdenv,
  fetchurl,
  autoPatchelfHook,
  openssl,
  vulkan-loader,
}:
stdenv.mkDerivation {
  pname = "glimmer";
  version = "b13895";
  src = fetchurl {
    url = "https://github.com/ggml-org/llama.cpp/releases/download/b13895/llama-b13895-bin-ubuntu-vulkan-x64.tar.gz";
    hash = "sha256-8XsegjCDZe0KCXp3N4FrgOD96CCEPt1EEvmuJbEd7nU=";
  };

  nativeBuildInputs = [autoPatchelfHook];
  buildInputs = [stdenv.cc.cc openssl vulkan-loader];
  dontStrip = true;
  dontBuild = true;

  # Keep dynamically loaded backends alongside the launcher.
  installPhase = ''
    mkdir -p "$out"/{bin,libexec/glimmer,lib/systemd/user}
    cp -a llama-server lib*.so* "$out/libexec/glimmer/"
    cat > "$out/bin/glimmer" <<'SCRIPT'
    #!${stdenv.shell}
    case "''${1:-start}" in
      start|stop|restart|status) exec systemctl --user "''${1:-start}" glimmer.service ;;
      *) echo "Usage: glimmer [start|stop|restart|status]" >&2; exit 2 ;;
    esac
    SCRIPT
    chmod +x "$out/bin/glimmer"
    substitute ${./glimmer.service} "$out/lib/systemd/user/glimmer.service" --replace-fail @out@ "$out"
  '';

  meta.platforms = ["x86_64-linux"];
}
