{ buildPythonPackage, fetchPypi, mlx, numba, numpy, torch, tqdm, more-itertools, tiktoken, huggingface-hub, scipy }:
buildPythonPackage rec {
  pname = "mlx-whisper";
  version = "0.4.3";
  format = "wheel";
  src = fetchPypi {
    pname = "mlx_whisper"; inherit version; format = "wheel";
    dist = "py3"; python = "py3";
    hash = "sha256-a4K2WXqZRkOj5Ulse8IppnLlyjCEWEVb/idudq4CRIk=";
  };
  dependencies = [ mlx numba numpy torch tqdm more-itertools tiktoken huggingface-hub scipy ];
  pythonImportsCheck = [ "mlx_whisper" ];
}
