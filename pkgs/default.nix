# Custom packages, that can be defined similarly to ones from nixpkgs
# You can build them using 'nix build .#example'
pkgs: {
  # example = pkgs.callPackage ./example { };
  glimmer = pkgs.callPackage ./glimmer {};
  sickle = pkgs.callPackage ./sickle {};
  rolecule = pkgs.callPackage ./rolecule {};
  scaffold = pkgs.callPackage ./scaffold {};
  protobuf3 = pkgs.callPackage ./protobuf3 {};
  ghidra-psx-ldr = pkgs.callPackage ./ghidra-psx-ldr {};
  ghidra-mcp = pkgs.callPackage ./ghidra-mcp {};
  freecad-mcp = pkgs.callPackage ./freecad-mcp {};
  pi = pkgs.callPackage ./pi {};
  jellyfin-plugin-oidc = pkgs.callPackage ./jellyfin-plugin-oidc {};
  bermuda = pkgs.callPackage ./bermuda {};
  pvpgn-server = pkgs.callPackage ./pvpgn-server {};
  scbw = pkgs.callPackage ./scbw {};
  starcraft-1161 = pkgs.callPackage ./starcraft-1161 {};
  project-reclaimer-dedicated = pkgs.callPackage ./project-reclaimer-dedicated {};
  reclaimer-bot = pkgs.callPackage ./reclaimer-bot {};
  reclaimer-rcon = pkgs.callPackage ./reclaimer-rcon {};
  bomradar = pkgs.callPackage ./bomradar {};
}
