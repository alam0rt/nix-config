{
  fetchFromGitHub,
  buildGoModule,
}:
buildGoModule rec {
  pname = "bomradar";
  version = "1.2.0";
  src = fetchFromGitHub {
    owner = "alam0rt";
    repo = pname;
    rev = "v${version}";
    hash = "sha256-u5ELYJHOWurQNHg9Z+kz7KlMkdcAddbhC+aXmajEe3s=";
  };
  vendorHash = null; # standard library only
  ldflags = ["-s" "-X main.version=v${version}"];

  meta = {
    description = "The Bureau of Meteorology's old radar loops, for browsers and curl";
    homepage = "https://github.com/${src.owner}/${src.repo}";
    mainProgram = pname;
  };
}
