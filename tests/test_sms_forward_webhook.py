#!/usr/bin/env python3
"""Run both webhook scripts with real curl and jq against a loopback server.

The legacy deletion test also needs a C compiler and json-c development files.
"""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import shlex
import socket
import subprocess
import tempfile
import threading
import unittest
from urllib.parse import quote

REPO = Path(__file__).resolve().parents[1]
LEGACY = REPO / 'application/sms_forwarder'
SCRIPTS = {
    'legacy': LEGACY / 'files/usr/bin/sms_forward_webhook.sh',
    'next': REPO / 'application/sms_forwarder_next/files/scripts/sms_forward_webhook.sh',
}
SENDER = '15550123456'
TIME = '2026-01-02 03:04:05'
CONTENT = 'privateSMS42 / +?#短信'
RESPONSE = 'privateResponse42'
AUTH = 'Bearer headerToken42'


class WebhookHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', 0))).decode()
        self.server.requests.append((self.command, self.path, self.headers.get('Authorization'), body))
        status = 200 if self.path == '/redirected' else self.server.status
        self.send_response(status)
        if status == 302:
            self.send_header('Location', '/redirected')
        self.end_headers()
        if status != 204:
            self.wfile.write(RESPONSE.encode())

    do_POST = do_GET

    def log_message(self, *args):
        pass


class WebhookDelivery(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix='webhook-')
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)
        logger = cls.root / 'logger'
        logger.write_text('#!/bin/sh\necho "$*" >&2\n')
        logger.chmod(0o755)
        cls.env = dict(PATH=str(cls.root) + os.pathsep + os.environ['PATH'],
                       CURL_HOME=tmp.name, NO_PROXY='*', SMS_SENDER=SENDER,
                       SMS_TIME=TIME, SMS_CONTENT=CONTENT)
        cls.server = HTTPServer(('127.0.0.1', 0), WebhookHandler)
        cls.server.requests = []
        thread = threading.Thread(target=cls.server.serve_forever, args=(0.05,))
        thread.start()
        cls.addClassCleanup(cls.server.server_close)
        cls.addClassCleanup(thread.join)
        cls.addClassCleanup(cls.server.shutdown)

    def config(self, method, port, auth=AUTH):
        config = {'webhook_url': f'http://127.0.0.1:{port}/urlToken42',
                  'request_method': method}
        if auth:
            config['headers'] = f'Authorization: {auth}'
        if method == 'POST':
            config['format'] = '{"from":"{SENDER}","text":"{CONTENT}"}'
        return config

    def run_script(self, script, config):
        return subprocess.run(['sh', script, json.dumps(config)], env=self.env, cwd=self.root,
                              text=True, capture_output=True, timeout=10)

    def assert_private(self, result):
        output = result.stdout + result.stderr
        secrets = ('urlToken42', 'headerToken42', RESPONSE, SENDER, 'privateSMS42')
        self.assertEqual([secret for secret in secrets if secret in output], [])

    def test_http_delivery(self):
        for name, script in SCRIPTS.items():
            for method in ('GET', 'POST'):
                path, body = '/urlToken42', ''
                if method == 'GET':
                    path += '/' + quote(f'{SENDER}/{CONTENT}({TIME})', safe='')
                else:
                    body = f'{{"from":"{SENDER}","text":"{CONTENT}"}}'
                for status, auth in ((200, AUTH), (204, None), (302, AUTH), (401, AUTH), (500, None)):
                    with self.subTest(script=name, method=method, status=status):
                        self.server.status = status
                        self.server.requests.clear()
                        config = self.config(method, self.server.server_port, auth)
                        result = self.run_script(script, config)
                        self.assertEqual(self.server.requests, [(method, path, auth, body)])
                        with self.subTest(check='exit status'):
                            if 200 <= status < 300:
                                self.assertEqual(result.returncode, 0, result.stderr)
                            else:
                                self.assertNotEqual(result.returncode, 0)
                        self.assert_private(result)

    def test_connection_refused(self):
        # Reserve the port without listening so another process cannot claim it.
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            for name, script in SCRIPTS.items():
                for method in ('GET', 'POST'):
                    with self.subTest(script=name, method=method):
                        result = self.run_script(script, self.config(method, sock.getsockname()[1]))
                        self.assertNotEqual(result.returncode, 0)
                        self.assert_private(result)

    def test_legacy_delete_after_forward(self):
        # Run one real polling round with the installed script path redirected to the fixture.
        src = LEGACY / 'src'
        source = (src / 'main.c').read_text()
        self.assertIn('/usr/bin/sms_forward_%s.sh', source)
        source = source.replace('/usr/bin/sms_forward_%s.sh', './sms_forward_%s.sh')
        program = '''
#define _GNU_SOURCE
#include <syslog.h>
#define syslog(level, ...) fprintf(stderr, __VA_ARGS__)
#define main daemon_main
''' + source + '''
#undef main
int main(void) {
    if (parse_config_file("config.json", &g_config) != 0) return 1;
    process_sms_messages(&g_config.modems[0]);
    return 0;
}
'''
        flags = shlex.split(os.getenv('JSON_C_CFLAGS', ''))
        libs = shlex.split(os.getenv('JSON_C_LIBS', '-ljson-c'))
        subprocess.run([os.getenv('CC', 'cc'), '-I', src, *flags, '-x', 'c', '-', *libs, '-o', 'poll'],
                       input=program, cwd=self.root, text=True, check=True)
        (self.root / 'sms_forward_webhook.sh').symlink_to(SCRIPTS['legacy'])
        modem = self.root / 'tom_modem'
        modem.write_text('#!/bin/sh\necho "$*" >> calls\nif [ "$5" = u ]; then cat sms.json; fi\n')
        modem.chmod(0o755)
        message = dict(index=7, sender=SENDER, content=CONTENT)
        (self.root / 'sms.json').write_text(json.dumps({'msg': [message]}))
        api = dict(api_type='webhook', api_config=self.config('POST', self.server.server_port))
        config = [dict(modem_port='mock', delete_after_forward=True, apis=[api])]
        (self.root / 'config.json').write_text(json.dumps(config))
        calls = self.root / 'calls'
        for status in (204, 500):
            with self.subTest(status=status):
                self.server.status = status
                self.server.requests.clear()
                calls.write_text('')
                result = subprocess.run(['./poll'], env=self.env, cwd=self.root, check=True,
                                        text=True, capture_output=True, timeout=10)
                self.assertEqual(len(self.server.requests), 1)
                expected = ['-d mock -u -o u']
                if status == 204:
                    expected.append('-d mock -u -o d -i 7')
                self.assertEqual(calls.read_text().splitlines(), expected)
                self.assert_private(result)


if __name__ == '__main__':
    unittest.main()
