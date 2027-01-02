{
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}: {
  imports = [inputs.omp.homeManagerModules.default];

  programs.omp.enable = true;

  # OMP and other providers share this file. Merge only the desktop target.
  home.activation.ompGlimmer = lib.mkIf (builtins.elem osConfig.networking.hostName ["desktop" "laptop"]) (
    lib.hm.dag.entryAfter ["writeBoundary"] ''
      models="$HOME/.omp/agent/models.yml"
      if [ -z "''${DRY_RUN_CMD:-}" ]; then
        mkdir -p "$(dirname "$models")"
        tmp=$(mktemp "$models.XXXXXX")
        if [ -f "$models" ]; then
          ${pkgs.yq-go}/bin/yq eval-all 'select(fileIndex == 0) * select(fileIndex == 1)' "$models" ${./omp-models.yml} > "$tmp"
        else
          cat ${./omp-models.yml} > "$tmp"
        fi
        mv "$tmp" "$models"
      fi
    ''
  );
}
