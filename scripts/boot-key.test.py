import os
import pathlib
import re
import subprocess
import tempfile
import textwrap
import unittest

MANIFEST = (
    pathlib.Path(__file__).parent.parent / "kustomize/virtualization/resources/kubevirt/vms/resourceset.yaml"
).read_text()
PROMPT_BYTES = 1_587_200
BOOTED_BYTES = 72_527_872

# Stands in for kubectl and the virsh it execs; state lives in files under $STATE.
KUBECTL = r"""#!/bin/sh
args="$*"
case "$args" in
  *"get pvc"*) echo disk-uid ;;
  *"get configmap"*) cat "$STATE/marked" 2>/dev/null ;;
  *"create configmap"*) echo manifest ;;
  *apply*) cat >/dev/null; echo disk-uid > "$STATE/marked" ;;
  *"jsonpath={.status.phase}"*) echo Running ;;
  *phaseTransitionTimestamps*) echo 2026-01-01T00:00:00Z ;;
  *"get pod"*) echo pod/virt-launcher-win ;;
  *" reset "*) echo reset >> "$STATE/calls" ;;
  *domstats*)
    [ "$STATS_EXIT" = 0 ] || exit "$STATS_EXIT"
    n=$(grep -c KEY_ "$STATE/calls" 2>/dev/null)
    if [ "${n:-0}" -ge "$PASS_AFTER" ]; then bytes=$BOOTED; else bytes=$PROMPT; fi
    printf 'Domain: vms_win\n  block.count=2\n  block.0.rd.bytes=0\n  block.1.rd.bytes=%s\n' "$bytes" ;;
  *send-key*) echo "${args##* }" >> "$STATE/calls"; exit "$SEND_EXIT" ;;
esac
"""

DATE = r"""#!/bin/sh
case "$*" in *-d*) echo 1000 ;; *) echo $((1000 + AGE)) ;; esac
"""


def script():
    block = re.search(r"- \|\n(                  ns=.*?\n)              env:", MANIFEST, re.S).group(1)
    return (textwrap.dedent(block)
            .replace("<< inputs.namespace | quote >>", '"vms"')
            .replace("<< inputs.name | quote >>", '"win"'))


class BootKeyTest(unittest.TestCase):
    def run_job(self, age=5, pass_after=3, send_exit=0, booted=BOOTED_BYTES, marked=False, stats_exit=0):
        with tempfile.TemporaryDirectory() as root:
            state = pathlib.Path(root)
            for name, body in (("kubectl", KUBECTL), ("date", DATE), ("sleep", "#!/bin/sh\n")):
                (state / name).write_text(body)
                (state / name).chmod(0o755)
            if marked:
                (state / "marked").write_text("disk-uid\n")
            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", STATE=root, AGE=str(age),
                       PASS_AFTER=str(pass_after), SEND_EXIT=str(send_exit),
                       STATS_EXIT=str(stats_exit),
                       PROMPT=str(PROMPT_BYTES), BOOTED=str(booted))
            result = subprocess.run(["sh", "-c", script()], env=env, capture_output=True, text=True)
            calls = (state / "calls").read_text().split() if (state / "calls").exists() else []
            return result.returncode, calls, (state / "marked").exists()

    def test_stops_pressing_once_the_guest_reads_the_installer(self):
        self.assertEqual(self.run_job(pass_after=3), (0, ["KEY_UP"] * 3, True))

    def test_presses_no_key_that_activates_a_control(self):
        code, calls, _ = self.run_job(pass_after=1000)
        self.assertEqual((code, set(calls), len(calls)), (0, {"KEY_UP"}, 90))

    def test_resets_a_guest_that_sits_at_the_prompt(self):
        self.assertEqual(self.run_job(age=60, pass_after=1), (0, ["reset", "KEY_UP"], True))

    def test_leaves_a_late_guest_that_already_booted(self):
        self.assertEqual(self.run_job(age=60, pass_after=0), (0, [], True))

    def test_does_not_reset_a_guest_whose_disk_reads_are_unreadable(self):
        self.assertEqual(self.run_job(age=60, stats_exit=1), (1, [], False))

    def test_presses_keys_for_an_early_guest_whose_disk_reads_are_unreadable(self):
        self.assertEqual(self.run_job(stats_exit=1), (0, ["KEY_UP"] * 90, True))

    def test_leaves_a_guest_that_has_run_for_two_minutes(self):
        self.assertEqual(self.run_job(age=120), (0, [], True))

    def test_exits_when_the_disk_is_marked(self):
        self.assertEqual(self.run_job(marked=True), (0, [], True))

    def test_fails_when_no_key_reaches_the_guest(self):
        code, _, marked = self.run_job(pass_after=1000, send_exit=1)
        self.assertEqual((code, marked), (1, False))


if __name__ == "__main__":
    unittest.main()
