with import <nixpkgs> {}; mkShell {
  packages = [
    clang
    lld
    patchelf
    ripgrep
    time
    (python3.withPackages (ps: [ ps.tiktoken ]))
  ];
}
