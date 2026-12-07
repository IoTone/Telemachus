# MLX from Apple's published wheels. nixpkgs' mlx builds without Metal (the
# Metal toolchain is not in the Nix sandbox), so it runs on the CPU only, which
# defeats the reason to use MLX at all. The wheels carry the prebuilt metallib.
#
# pip unpacks `mlx` and `mlx-metal` into ONE `mlx/` directory, and core's
# extension finds libmlx.dylib relative to itself, so the Metal wheel is
# unpacked into this package's own site-packages rather than kept as a second
# store path the loader would never look in.
{ buildPythonPackage, fetchurl, unzip, python }:
let
  metalWheel = fetchurl {
    url = "https://files.pythonhosted.org/packages/82/9f/de0f97f5f59cef6335c5a22ce9f262da0f1743f70e7ab080286f5fb3bdee/mlx_metal-0.32.5-py3-none-macosx_14_0_arm64.whl";
    hash = "sha256-xmLDVDucXaLL4SEmnN8JnRREekjawtTT6Wll3zYpx4c=";
  };
in buildPythonPackage {
  pname = "mlx"; version = "0.32.5"; format = "wheel";
  src = fetchurl {
    url = "https://files.pythonhosted.org/packages/66/ec/6cedcbb4d73cf883318d19f364d77e01895b0c13f58fc6b039d77307fbb4/mlx-0.32.5-cp314-cp314-macosx_14_0_arm64.whl";
    hash = "sha256-T7737aKfVojn3xI3jr9cFCjUAonYNI+Tq/Sbvurfy9k=";
  };
  nativeBuildInputs = [ unzip ];
  # The wheel names mlx-metal as a separate distribution; it is merged in below.
  dontCheckRuntimeDeps = true;
  postInstall = ''
    unzip -q -o ${metalWheel} 'mlx/*' -d $out/${python.sitePackages}
  '';
  pythonImportsCheck = [ "mlx.core" ];
}
