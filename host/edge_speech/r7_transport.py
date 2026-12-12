"""The desktop checks the configured SSH server identity before authenticating."""
import base64
from contextlib import contextmanager
import hashlib
from hmac import compare_digest
import os
from pathlib import Path
import re
import socket

SAMPLE_RATE = 16000
BOARD_HOST = os.getenv("FZ3B_ADDRESS", "169.254.220.254")


def host_pin():
    pin = os.getenv("FZ3B_HOST_PIN")
    path = Path(__file__).resolve().parents[2] / "board-pin.txt"
    if pin is None and path.is_file():
        pin = path.read_text(encoding="utf-8-sig").strip()
    return pin or ""


def verify_host(key, expected):
    if not re.fullmatch(r"SHA256:[A-Za-z0-9+/]{43}", expected or ""):
        raise ConnectionError("请将从板端核实的 SSH 主机指纹写入 board-pin.txt，再连接。")
    actual = "SHA256:" + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip("=")
    if not compare_digest(actual, expected):
        raise ConnectionError("SSH 主机指纹不符，已停止连接。请从板端串口核实主机身份。")


@contextmanager
def connect(host, username, password, expected_host_key):
    import paramiko
    with socket.create_connection((host, 22), timeout=8) as wire, paramiko.Transport(wire) as ssh:
        ssh.banner_timeout = ssh.auth_timeout = 8
        ssh.start_client(timeout=8)
        verify_host(ssh.get_remote_server_key(), expected_host_key)
        if password:
            ssh.auth_password(username, password, fallback=False)
        else:
            agent = paramiko.Agent()
            try:
                for key in agent.get_keys():
                    try:
                        ssh.auth_publickey(username, key)
                    except paramiko.AuthenticationException:
                        continue
                    if ssh.is_authenticated():
                        break
            finally:
                agent.close()
        if not ssh.is_authenticated():
            raise ConnectionError("SSH 认证失败，请检查账户和 SSH 代理。")
        yield ssh
