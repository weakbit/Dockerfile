"""Exercise the publisher without contacting Docker or a registry."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "push-local.sh"
ROWS = """id3 webdevops/php 8.5-trixie
id2 webdevops/php 8.5-alpine3.24
id1 webdevops/php 8.2-trixie
id2 webdevops/php-dev 8.5-alpine3.24
id4 webdevops/apache alpine
"""
MOCK_DOCKER = """#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
with open(os.environ['MOCK_LOG'], 'a') as log:
    log.write(json.dumps(args) + '\\n')
if args[:2] == ['image', 'ls']:
    print(os.environ['MOCK_ROWS'], end='')
    sys.exit(int(os.environ.get('MOCK_LIST_EXIT', '0')))
if args[:2] in (['image', 'tag'], ['image', 'push']):
    sys.exit(1 if args[1] == os.environ.get('MOCK_FAIL_ACTION') else 0)
sys.exit(99)
"""


class PushLocalTest(unittest.TestCase):
    def run_script(self, rows=ROWS, arguments=(), **overrides):
        with tempfile.TemporaryDirectory() as directory:
            mock = Path(directory) / "docker"
            mock.write_text(MOCK_DOCKER)
            mock.chmod(0o755)
            log = Path(directory) / "calls.jsonl"
            environment = dict(os.environ, PATH=directory + os.pathsep + os.environ['PATH'],
                               MOCK_ROWS=rows, MOCK_LOG=str(log), **overrides)
            result = subprocess.run(['bash', str(SCRIPT), *arguments], env=environment,
                                    capture_output=True, text=True)
            calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
            return result, calls

    def test_all_tags_are_published_in_order(self):
        result, calls = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls[0], ['image', 'ls', '--filter',
                                   'label=com.webdevops.local-build=true', '--filter',
                                   'reference=webdevops/*', '--format',
                                   '{{.ID}} {{.Repository}} {{.Tag}}'])
        expected = []
        for source, image_id in [('webdevops/apache:alpine', 'id4'),
                                 ('webdevops/php-dev:8.5-alpine3.24', 'id2'),
                                 ('webdevops/php:8.2-trixie', 'id1'),
                                 ('webdevops/php:8.5-alpine3.24', 'id2'),
                                 ('webdevops/php:8.5-trixie', 'id3')]:
            target = 'ghcr.io/weakbit/' + source
            expected.extend([['image', 'tag', image_id, target], ['image', 'push', target]])
            self.assertIn(source + ' -> ' + target, result.stdout)
        self.assertEqual(calls[1:], expected)

    def test_dry_run_only_lists_images(self):
        result, calls = self.run_script(arguments=('--dry-run',))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 1)
        self.assertEqual(result.stdout.count('docker image tag '), 5)
        self.assertEqual(result.stdout.count('docker image push '), 5)
        self.assertNotIn(':latest', result.stdout)

    def test_only_latest_tags_do_not_publish(self):
        for arguments in [(), ('--dry-run',)]:
            with self.subTest(arguments=arguments):
                result, calls = self.run_script(
                    rows='id1 webdevops/php latest\nid2 webdevops/apache latest\n',
                    arguments=arguments)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(calls), 1)
                self.assertIn('No eligible', result.stdout)

    def test_latest_is_skipped_in_mixed_inputs(self):
        rows = ROWS + 'id3 webdevops/php latest\nid5 webdevops/apache latest\n'
        for arguments in [(), ('--dry-run',)]:
            with self.subTest(arguments=arguments):
                result, calls = self.run_script(rows=rows, arguments=arguments)
                baseline, expected_calls = self.run_script(arguments=arguments)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, baseline.stdout)
                self.assertEqual(calls, expected_calls)
                self.assertNotIn(':latest', result.stdout)

    def test_multiple_tags_on_one_image_are_preserved(self):
        result, calls = self.run_script(rows='id1 webdevops/php 8.2-trixie\nid1 webdevops/php 8.5-trixie\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 5)

    def test_empty_or_untagged_images_do_not_publish(self):
        for rows in ['', 'id1 webdevops/php <none>\nid2 other/php 8.5-trixie\n']:
            with self.subTest(rows=rows):
                result, calls = self.run_script(rows=rows)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(calls), 1)
                self.assertIn('No ', result.stdout)

    def test_list_failure_stops_publication(self):
        result, calls = self.run_script(MOCK_LIST_EXIT='1')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(len(calls), 1)
        self.assertIn('Failed to list', result.stderr)

    def test_tag_or_push_failure_stops_publication(self):
        for action, count in [('tag', 2), ('push', 3)]:
            with self.subTest(action=action):
                result, calls = self.run_script(MOCK_FAIL_ACTION=action)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(len(calls), count)

    def test_invalid_arguments_do_not_call_docker(self):
        for arguments in [('--invalid',), ('--dry-run', '--dry-run')]:
            with self.subTest(arguments=arguments):
                result, calls = self.run_script(arguments=arguments)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(calls, [])


if __name__ == '__main__':
    unittest.main()
