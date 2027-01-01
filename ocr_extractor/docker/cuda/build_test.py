import importlib.util
import os
import sys
import tempfile
import unittest
from unittest.mock import patch


def load_build_module():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "build.py")
    spec = importlib.util.spec_from_file_location("ocr_cuda_build", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


build = load_build_module()


class BuildCudaConfigTest(unittest.TestCase):
    def test_pytorch_cuda_tag_valid_versions(self):
        self.assertEqual(build.pytorch_cuda_tag("13.0.0"), "cu130")
        self.assertEqual(build.pytorch_cuda_tag("12.8.0"), "cu128")
        self.assertEqual(build.pytorch_cuda_tag("12.6"), "cu126")
        self.assertEqual(build.pytorch_cuda_tag("cpu"), "cpu")
        self.assertEqual(build.pytorch_cuda_tag("CPU"), "cpu")

    def test_pytorch_cuda_tag_invalid_versions(self):
        for bad in ["", "13", "abc.def", "13."]:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    build.pytorch_cuda_tag(bad)

    def test_build_docker_command_includes_cuda_args(self):
        cmd = build.build_docker_command(
            target_tag="geonix/wtt-stream-match-finder-cuda:mineru",
            model="mineru",
            cuda_version="13.0.0",
            build_context_dir="/tmp/ctx",
            no_cache=True,
        )
        self.assertIn("--no-cache", cmd)
        self.assertIn("MODEL=mineru", cmd)
        self.assertIn("CUDA_VERSION=13.0.0", cmd)
        self.assertIn("PYTORCH_CUDA_TAG=cu130", cmd)
        self.assertEqual(cmd[-1], "/tmp/ctx")

    def test_build_docker_command_rejects_cpu(self):
        with self.assertRaises(ValueError):
            build.build_docker_command(
                target_tag="geonix/wtt-stream-match-finder-cuda:mineru",
                model="mineru",
                cuda_version="cpu",
                build_context_dir="/tmp/ctx",
            )

    def test_setup_local_env_creates_venv_and_installs_deps(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            ocr_dir = os.path.join(tmpdir, "ocr_extractor")
            os.makedirs(ocr_dir)
            req_train = os.path.join(ocr_dir, "requirements-train.txt")
            with open(req_train, "w") as fh:
                fh.write("-r requirements.txt\n")
            venv_dir = os.path.join(tmpdir, "venv")
            pip_bin = os.path.join(venv_dir, "bin", "pip")

            with patch.object(build.subprocess, "run") as mock_run:
                build.setup_local_env(tmpdir, "12.8.0", venv_dir)

            self.assertEqual(
                mock_run.call_args_list,
                [
                    unittest.mock.call([sys.executable, "-m", "venv", venv_dir], check=True),
                    unittest.mock.call(
                        [
                            pip_bin,
                            "install",
                            "torch",
                            "torchvision",
                            "--index-url",
                            "https://download.pytorch.org/whl/cu128",
                        ],
                        check=True,
                    ),
                    unittest.mock.call([pip_bin, "install", "-r", req_train], check=True),
                ],
            )

    def test_setup_local_env_skips_venv_creation_when_pip_exists_cpu(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            ocr_dir = os.path.join(tmpdir, "ocr_extractor")
            os.makedirs(ocr_dir)
            req_train = os.path.join(ocr_dir, "requirements-train.txt")
            with open(req_train, "w") as fh:
                fh.write("-r requirements.txt\n")
            venv_dir = os.path.join(tmpdir, "venv")
            pip_bin = os.path.join(venv_dir, "bin", "pip")
            os.makedirs(os.path.dirname(pip_bin))
            with open(pip_bin, "w") as fh:
                fh.write("")

            with patch.object(build.subprocess, "run") as mock_run:
                build.setup_local_env(tmpdir, "cpu", venv_dir)

            self.assertEqual(
                mock_run.call_args_list,
                [
                    unittest.mock.call(
                        [
                            pip_bin,
                            "install",
                            "torch",
                            "torchvision",
                            "--index-url",
                            "https://download.pytorch.org/whl/cpu",
                        ],
                        check=True,
                    ),
                    unittest.mock.call([pip_bin, "install", "-r", req_train], check=True),
                ],
            )


if __name__ == "__main__":
    unittest.main()
