"""运行 python3 tools/test-tun.py 即可测试，不依赖 Docker、本机配置或网络。"""
import copy
import json
import os
from pathlib import Path
import subprocess
import unittest

PROXY = Path(__file__).resolve().parents[1] / "proxy"
TEMPLATE = json.loads((PROXY / "sing-box.json.example").read_text())


def render(config, gateway, *interfaces):
    rows = "\n".join(f"{n}: eth{n}    inet {addr} scope global" for n, addr in enumerate(interfaces))
    rows += "\n9: tun0    inet 10.255.255.1/30 scope global"  # 热加载时已有的 TUN 网卡
    return subprocess.run(
        ["awk", "-v", f"gateway={gateway}", "-f", str(PROXY / "tun-address.awk")],
        env={**os.environ, "INTERFACES": rows},
        input=json.dumps(config, indent=2), capture_output=True, text=True,
    )


class TunAddressTest(unittest.TestCase):
    def setUp(self):
        self.config = copy.deepcopy(TEMPLATE)
        self.tun = self.config["inbounds"][0]

    def check_result(self, expected, gateway, *interfaces):
        result = render(self.config, gateway, *interfaces)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), expected)

    def test_default_and_reload(self):
        self.check_result(self.config, "172.19.0.1", "172.19.0.2/16")

    def test_legacy_overlap_and_custom_proxy(self):
        self.config["outbounds"][0].update(server="10.255.255.2", server_port=10808)
        for addr in ("172.19.0.1/30", "172.19.66.5/30", "172.16.0.1/12"):
            self.tun["address"] = addr
            expected = copy.deepcopy(self.config)
            expected["inbounds"][0]["address"] = "10.0.255.1/30"
            self.check_result(expected, "172.19.0.1", "172.19.0.2/16")

    def test_custom_bridge_dual_stack(self):
        self.tun["address"] = ["10.255.255.1/30", "fd00::1/126"]
        expected = copy.deepcopy(self.config)
        tun = expected["inbounds"][0]
        tun["address"][0] = "172.31.255.1/30"
        tun["route_exclude_address"].insert(0, "10.3.4.1/32")
        self.check_result(expected, "10.3.4.1", "10.3.4.2/8")

    def test_adjacent_subnet_with_single_exclusion(self):
        self.tun["route_exclude_address"] = "127.0.0.0/8"
        expected = copy.deepcopy(self.config)
        expected["inbounds"][0]["route_exclude_address"] = ["10.255.255.5/32", "127.0.0.0/8"]
        self.check_result(expected, "10.255.255.5", "10.255.255.6/30")

    def test_exhausted_pool_fails_closed(self):
        result = render(self.config, "10.0.0.1", "10.0.0.2/8", "172.16.0.2/12", "192.168.0.2/16")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
