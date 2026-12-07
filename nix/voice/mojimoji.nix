{ buildPythonPackage, fetchPypi, cython, setuptools, lib }:
buildPythonPackage rec {
  pname = "mojimoji";
  version = "0.0.13";
  pyproject = true;
  src = fetchPypi { inherit pname version; hash = "sha256-Dm0vuiLMi/Eypb3zqWQpbZKHphjQloGhKGjw/VGOQjA="; };
  build-system = [ setuptools cython ];
  pythonImportsCheck = [ "mojimoji" ];
}
