import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'install.sh'


class InstallerTests(unittest.TestCase):
    def bash(self, body):
        return subprocess.run(['bash', '-c', 'source "$1"; ' + body, 'test', str(SCRIPT)], text=True, capture_output=True)

    def test_manifest_has_all_22_requested_apps(self):
        result = self.bash('printf "%s\\n" "${APP_NAMES[@]}"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            'Docker Engine', 'Docker Compose Plugin', 'OpenSSH Server', 'Tailscale',
            'UFW', 'Git', 'FFmpeg', 'ALSA Utils', 'Python 3 pip', 'Python 3 venv',
            'htop', 'btop', 'lm-sensors', 'smartmontools', 'tmux', 'jq', 'rsync',
            'USB Utils', 'ethtool', 'iotop', 'ncdu', 'iperf3'])

    def test_restricted_updates_preserve_other_repository_indexes(self):
        lines = [line for line in SCRIPT.read_text().splitlines() if 'Dir::Etc::sourcelist=' in line]
        self.assertEqual(len(lines), 2)
        for line in lines:
            self.assertIn('APT::Get::List-Cleanup=0', line)

    def test_help_is_side_effect_free(self):
        result = subprocess.run(['bash', str(SCRIPT), '--help'], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('--skip-services', result.stdout)

    def test_unknown_option_is_rejected(self):
        result = subprocess.run(['bash', str(SCRIPT), '--invalid'], capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)

    def test_package_manifest_is_aligned(self):
        result = self.bash('printf "%s %s" "${#APP_NAMES[@]}" "${#APP_PACKAGES[@]}"')
        self.assertEqual(result.stdout, '22 22')

    def test_step_captures_stdout_stderr_and_original_exit(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash(f'''LOG_DIR={directory}; mkdir -p "$LOG_DIR/steps"; STEP_NUMBER=1;
                run_step broken bash -c 'echo stdout-cause; echo stderr-cause >&2; exit 42';
                printf 'RESULT=%s LAST=%s' "$?" "$LAST_RC"''')
            self.assertIn('RESULT=42 LAST=42', result.stdout)
            errors = pathlib.Path(directory, 'errors.log').read_text()
            self.assertIn('stdout-cause', errors)
            self.assertIn('stderr-cause', errors)
            self.assertIn('exit=42', errors)

    def test_failed_app_does_not_prevent_next_app(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash(f'''LOG_DIR={directory}; mkdir -p "$LOG_DIR/steps"; STEP_NUMBER=1;
                apt-get() {{ if [[ " $* " == *' ffmpeg '* ]]; then echo 'download failed' >&2; return 100; fi; }};
                dpkg-query() {{ if [[ $* == *Version* ]]; then printf 1.0; else printf 'install ok installed'; fi; }};
                install_app 6; install_app 5;
                printf 'FFMPEG=%s GIT=%s REASON=%s' "${{APP_STATUS[6]}}" "${{APP_STATUS[5]}}" "${{APP_REASON[6]}}"''')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('FFMPEG=FALHOU GIT=OK', result.stdout)
            self.assertIn('exit=100', result.stdout)

    def test_apt_success_requires_dpkg_verification(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash(f'''LOG_DIR={directory}; mkdir -p "$LOG_DIR/steps"; STEP_NUMBER=1;
                apt-get() {{ return 0; }}; dpkg-query() {{ printf 'deinstall ok config-files'; }};
                install_app 5; printf 'STATUS=%s' "${{APP_STATUS[5]}}"''')
            self.assertIn('STATUS=FALHOU', result.stdout)

    def test_failed_service_is_reported(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash(f'''LOG_DIR={directory}; mkdir -p "$LOG_DIR/steps"; STEP_NUMBER=1;
                APP_STATUS[2]=OK; systemctl() {{ echo 'unit failed' >&2; return 1; }};
                activate_service 2 ssh; printf 'STATUS=%s REASON=%s' "${{APP_STATUS[2]}}" "${{APP_REASON[2]}}"''')
            self.assertIn('STATUS=FALHOU', result.stdout)
            self.assertIn('serviço ssh falhou', result.stdout)

    def test_log_write_failure_is_not_success(self):
        with tempfile.TemporaryDirectory() as directory:
            pathlib.Path(directory, 'install.log').symlink_to('/dev/full')
            result = self.bash(f'''LOG_DIR={directory}; mkdir -p "$LOG_DIR/steps"; STEP_NUMBER=1;
                run_step test true; printf 'RESULT=%s' "$?"''')
            self.assertNotIn('RESULT=0', result.stdout)

    def test_report_write_failure_is_not_success(self):
        with tempfile.TemporaryDirectory() as directory:
            pathlib.Path(directory, 'results.tsv').symlink_to('/dev/full')
            result = self.bash(f'''LOG_DIR={directory}; START_SECONDS=$SECONDS; START_DATE=test;
                for i in "${{!APP_NAMES[@]}}"; do record "$i" OK verified; done;
                finalize 0''')
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn('Instalação concluída.', result.stdout)

    def test_summary_contains_every_app_and_elapsed(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash(f'''LOG_DIR={directory}; START_SECONDS=$SECONDS; START_DATE=test;
                for i in "${{!APP_NAMES[@]}}"; do record "$i" OK verified; done;
                finalize 0''')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('22/22 OK; 0 falhas', result.stdout)
            self.assertIn('Tempo total:', result.stdout)
            self.assertEqual(len(pathlib.Path(directory, 'results.tsv').read_text().splitlines()), 23)

    def test_interruption_marks_unprocessed_apps_as_failed(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash(f'''LOG_DIR={directory}; START_SECONDS=$SECONDS; START_DATE=test;
                CURRENT_STEP='network'; record 5 OK verified; finalize 143''')
            self.assertEqual(result.returncode, 143)
            self.assertIn('1/22 OK; 21 falhas', result.stdout)
            failed = pathlib.Path(directory, 'failed-apps.log').read_text()
            self.assertIn('network (exit=143)', failed)
            self.assertEqual(len(failed.splitlines()), 21)


if __name__ == '__main__':
    unittest.main()
