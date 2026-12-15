{
  fetchFromGitHub,
  buildGoModule,
}:
buildGoModule rec {
  pname = "bomradar";
  version = "1.3.0";
  src = fetchFromGitHub {
    owner = "alam0rt";
    repo = pname;
    rev = "v${version}";
    hash = "sha256-RYjDdO4qA19z5Dy+x55poFxjxaPrpRMqYYvF0Ziz6Fg=";
  };
  vendorHash = null; # standard library only
  ldflags = ["-s" "-X main.version=v${version}"];

  meta = {
    description = "The Bureau of Meteorology's old radar loops, for browsers and curl";
    homepage = "https://github.com/${src.owner}/${src.repo}";
    mainProgram = pname;
  };
}
