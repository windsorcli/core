import pathlib
import shutil
import tempfile
import unittest

import render_check

DIGEST = "@sha256:" + "0" * 64
VENDORED = render_check.VENDORED_HEADER + "\n"


def pod(name, image):
    return f"apiVersion: v1\nkind: Pod\nmetadata:\n  name: {name}\nspec:\n  containers:\n    - name: app\n      image: {image}\n"


def kustomization(kind="Kustomization", **sections):
    api = "v1alpha1" if kind == "Component" else "v1beta1"
    text = f"apiVersion: kustomize.config.k8s.io/{api}\nkind: {kind}\n"
    for key, entries in sections.items():
        text += f"{key}:\n" + "".join(f"  - {e}\n" for e in entries)
    return text


@unittest.skipUnless(shutil.which("yq") and shutil.which("kustomize"), "needs yq and kustomize")
class CheckTest(unittest.TestCase):
    def check(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            for name, text in files.items():
                path = pathlib.Path(tmp, name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            return render_check.check(pathlib.Path(tmp), "kustomize", ".github/render-check.yaml")[1]

    def app(self, image, **extra):
        return {
            "kustomize/app/kustomization.yaml": kustomization(resources=["pod.yaml"]),
            "kustomize/app/pod.yaml": pod("app", image),
            **extra,
        }

    def test_image_with_a_digest_passes(self):
        self.assertEqual(self.check(self.app("nginx:1" + DIGEST)), {})

    def test_image_without_a_digest_fails(self):
        failures = self.check(self.app("nginx:1"))
        self.assertEqual(failures, {"images without @sha256:": ["nginx:1 in kustomize/app"]})

    def test_allow_list_lets_an_image_pass(self):
        allow = {".github/render-check.yaml": "unpinned:\n  - 'nginx:.+'\n"}
        self.assertEqual(self.check(self.app("nginx:1", **allow)), {})

    def test_unknown_allow_list_key_fails(self):
        with self.assertRaises(SystemExit):
            self.check(self.app("nginx:1", **{".github/render-check.yaml": "unpined: []\n"}))

    def test_patch_that_removes_a_vendored_key_fails(self):
        upstream = "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: c\ndata:\n  a: '1'\n  b: '2'\n"
        files = {
            "kustomize/c/kustomization.yaml": kustomization(resources=["c.yaml"])
            + "patches:\n  - target:\n      kind: ConfigMap\n    patch: '[{\"op\": \"remove\", \"path\": \"/data/b\"}]'\n",
            "kustomize/c/c.yaml": VENDORED + upstream,
        }
        self.assertEqual(
            self.check(files), {"patches that remove upstream values": ["kustomize/c/c.yaml: ConfigMap/c .data.b"]}
        )
        files[".github/render-check.yaml"] = "removals:\n  - ConfigMap/c .data.b\n"
        self.assertEqual(self.check(files), {})

    def test_component_that_its_parent_already_includes_renders(self):
        files = {
            "kustomize/a/kustomization.yaml": kustomization("Component", resources=["pod.yaml"], components=["sub"]),
            "kustomize/a/pod.yaml": pod("app", "nginx:1" + DIGEST),
            "kustomize/a/sub/kustomization.yaml": kustomization("Component", resources=["sa.yaml"])
            + "patches:\n  - target:\n      kind: Pod\n    patch: '[{\"op\": \"add\", \"path\": \"/spec/serviceAccountName\", \"value\": \"s\"}]'\n",
            "kustomize/a/sub/sa.yaml": "apiVersion: v1\nkind: ServiceAccount\nmetadata:\n  name: s\n",
        }
        self.assertEqual(self.check(files), {})


if __name__ == "__main__":
    unittest.main()
