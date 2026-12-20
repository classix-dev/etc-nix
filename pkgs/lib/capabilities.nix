# What a client build needs or can do, read from its source tree or its version.
#
# Source trees are only read when they are already in the store (a flake input, a path): reading a
# derivation's output here would be import-from-derivation.
{ lib }:
rec {
  # The release a version string names, as "x.y.z": "2.3.0", "v2.3.0", "1.38.1.1" and "1.17.4-etc.1"
  # all parse; a branch name, a commit hash or a two-part "2.3" give null, an unknown version that
  # no comparison is made on.
  numericVersion =
    version:
    let
      m = builtins.match "v?([0-9]+)\\.([0-9]+)\\.([0-9]+)([.-].*)?" version;
    in
    if m == null then null else lib.concatStringsSep "." (lib.take 3 m);

  # A file of a source tree, or null. Takes a path, a flake input or other attrset with outPath that
  # is not a derivation, or a string whose context holds only store paths (`"${inputs.x}"`,
  # `inputs.x.outPath`); anything that would need a build to read is skipped.
  readSourceFile =
    src: rel:
    let
      # A string is readable when its context holds store paths and no derivation outputs.
      storeString =
        s:
        builtins.isString s
        && builtins.getContext s != { }
        && lib.all (c: !(c ? outputs || c ? allOutputs)) (lib.attrValues (builtins.getContext s));
      readable =
        if src == null || lib.isDerivation src then
          false
        else if builtins.isPath src then
          true
        else if builtins.isAttrs src then
          src ? outPath && (builtins.isPath src.outPath || storeString src.outPath)
        else
          storeString src;
      file = "${src}/${rel}";
    in
    if readable && builtins.pathExists file then builtins.readFile file else null;

  # go-ethereum from d5e796d22 (2026-10-15) on links pk910/hashtree-bindings, whose prebuilt
  # libhashtree.a `go mod vendor` drops, so such trees need proxyVendor.
  goNeedsProxyVendor =
    src:
    let
      goMod = readSourceFile src "go.mod";
    in
    goMod != null && lib.hasInfix "pk910/hashtree-bindings" goMod;

  # Nethermind with the ETC plugin, by the Nethermind release it runs on. Unknown → { }.
  #   usesConfigsDir  Nethermind 2.3.0 embeds its own configs and reads the plugin's (classic,
  #                   mordor), shipped as .json since, only through --configs-dir.
  nethermind =
    baseVersion:
    let
      v = numericVersion baseVersion;
    in
    lib.optionalAttrs (v != null) {
      usesConfigsDir = lib.versionAtLeast v "2.3.0";
    };
}
