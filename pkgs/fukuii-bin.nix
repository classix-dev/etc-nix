# fukuii = the Scala/JVM Ethereum Classic client (chippr-robotics/fukuii, a continuation of IOHK's
# Mantis), shipped as the universal distribution its release workflow publishes (like
# pkgs/besu-etc-bin.nix — a released bundle of jars, not built from source). Upstream has no Nix
# packaging of its own.
#
# The release tarball `fukuii-<version>.tgz` is an sbt-native-packager "universal" dist rooted at
# `fukuii-<version>/`: bin/fukuii (the bash launcher), lib/*.jar, conf/ (app.conf, the network
# profiles and conf/base/*, logback.xml, application.ini) and, before 0.15.8, kanela-agent/. The launcher locates
# all of it relative to its own path (`$app_home/../lib`, `$app_home/../conf/…`), so the tree is
# copied to $out as is and bin/fukuii is wrapped in place, never moved.
#
# What the launcher adds to every start, and which this package keeps by going through it:
#   - conf/application.ini: -Xmx3g -Xms1g, G1, MaxDirectMemorySize=512M, ExitOnOutOfMemoryError,
#     and -XX:-ReduceAllocationMerges (a JDK 23+ C2 miscompile upstream will not run a consensus
#     client without; the node logs an ERROR at start when it is missing).
#   - -javaagent:kanela-agent (Kamon instrumentation, before 0.15.8), -Dconfig.file=conf/app.conf,
#     -Dlogback.configurationFile=conf/logback.xml, -XX:DisableIntrinsic=_base64_decodeBlock.
# A later -J-Xmx / -Dconfig.file on the command line wins over these (last one wins in the JVM).
# JAVA_OPTS does NOT: the launcher puts it first, so it cannot override application.ini's -Xmx.
#
# JDK: the release targets Java 25 ("JDK 25 (or newer). Earlier JDKs will not start the node",
# RELEASE), so jdk25_headless is the default. The launcher shells out to realpath/dirname, sed, awk
# and cut, so those go on its PATH here rather than in each systemd unit.
#
# Get the hash with `nix store prefetch-file <url>`; the release's SHA256SUMS.txt lists the same
# digest in hex.
{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  coreutils,
  gawk,
  gnused,
  jdk25_headless,
  # NB: named runtimeJdk, NOT jdk — callPackage would auto-fill a `jdk` arg from pkgs.jdk (the
  # default JDK, currently 21), and fukuii refuses to start on anything below 25.
  runtimeJdk ? jdk25_headless,
  version,
  url ? "https://github.com/chippr-robotics/fukuii/releases/download/v${version}/fukuii-${version}.tgz",
  hash,
}:
stdenvNoCC.mkDerivation {
  pname = "fukuii";
  inherit version;

  src = fetchurl { inherit url hash; };

  nativeBuildInputs = [ makeWrapper ];

  sourceRoot = "fukuii-${version}";

  installPhase = ''
    runHook preInstall
    # The .bat launchers are Windows-only, and bin/fukuii-vm execs `fukuii vm-server`, a command
    # the launcher no longer has (App.scala: "HIBERNATED: vm-server").
    rm bin/*.bat bin/fukuii-vm
    mkdir -p $out
    cp -r bin lib conf $out/
    # Releases before 0.15.8 also ship the Kanela agent, which their launcher loads.
    if [ -d kanela-agent ]; then cp -r kanela-agent $out/; fi
    wrapProgram $out/bin/fukuii \
      --set JAVA_HOME ${runtimeJdk} \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          gawk
          gnused
        ]
      }
    runHook postInstall
  '';

  meta = {
    description = "Fukuii, a Scala Ethereum Classic client (continuation of Mantis), release distribution";
    homepage = "https://github.com/chippr-robotics/fukuii";
    # The repository and build.sbt say Apache-2.0. The LICENSE file inside the release tarball
    # is Mantis's old MIT text, a leftover in src/universal/.
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryBytecode ];
    mainProgram = "fukuii";
    platforms = lib.platforms.linux;
  };
}
