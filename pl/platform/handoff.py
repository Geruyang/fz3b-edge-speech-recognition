"""Validate the hardware handoff and produce the PS configuration payload."""
from hashlib import sha256
from pathlib import Path
import re
from xml.etree import ElementTree
from zipfile import ZipFile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def bit_payload(raw):
    pos = 2 + int.from_bytes(raw[:2], "big")
    require(raw[pos:pos+2] == b"\x00\x01", "invalid Xilinx BIT container")
    pos += 2
    for key in b"abcde":
        require(pos < len(raw) and raw[pos] == key, "invalid Xilinx BIT field")
        size_width = 4 if key == ord("e") else 2
        data_start = pos + 1 + size_width
        size = int.from_bytes(raw[pos+1:data_start], "big")
        pos = data_start + size
        require(0 < size and pos <= len(raw), "invalid Xilinx BIT field length")
    require(pos == len(raw) and size % 4 == 0, "invalid Xilinx BIT payload length")
    return raw[data_start:pos]


def platform_identity(bit, xsa):
    if bit is None:
        return bytes(12), b"", "0" * 64
    bit_body = bit_payload(bit.read_bytes())
    with ZipFile(xsa) as exported:
        bit_name, = (name for name in exported.namelist() if name.endswith(".bit"))
        hwh_name, = (name for name in exported.namelist() if Path(name).name == "platform.hwh")
        require(bit_body == bit_payload(exported.read(bit_name)), "BIT and XSA PCAP payloads differ")
        handoff = ElementTree.fromstring(exported.read(hwh_name))
    build_id = hwh_identity(handoff)
    pcap = bytearray(len(bit_body))
    for lane in range(4):
        pcap[lane::4] = bit_body[3-lane::4]
    require(pcap[80:84] == b"\x66\x55\x99\xaa", "invalid PCAP sync")
    return build_id, bytes(pcap), digest(xsa)


def hwh_integer(text):
    if re.fullmatch(r'"[01]+"', text):
        return int(text.strip('"'), 2)
    return int(text, 0)


def hwh_identity(handoff):
    modules = {mod.attrib["INSTANCE"]: mod for mod in handoff.findall(".//MODULE")}
    caps = {p.attrib["NAME"]: p.attrib["VALUE"] for p in modules["capability"].findall("./PARAMETERS/PARAMETER")}
    job = {p.attrib["NAME"]: p.attrib["VALUE"] for p in modules["job"].findall("./PARAMETERS/PARAMETER")}
    build = hwh_integer(caps["BUILD_ID"])
    require(hwh_integer(caps["PROFILE_ID"]) == 18 and build and hwh_integer(job["BUILD_ID"]) == build,
            "D4 and mailbox build identities differ")
    control_ranges = [r for r in modules["ps"].findall(".//MEMRANGE") if r.get("INSTANCE") == "job"]
    require(len(control_ranges) == 1 and all(
        (hwh_integer(r.attrib["BASEVALUE"]), hwh_integer(r.attrib["HIGHVALUE"]),
         r.get("MASTERBUSINTERFACE"), r.get("SLAVEBUSINTERFACE")) == (0xa0010000, 0xa001ffff, "M_AXI_HPM0_FPD", "S_AXI")
        for r in control_ranges),
            "SANM control resource differs from XSA")
    masters = {"m_axi_" + name for name in ("activations", "weights", "parameters", "workspace",
                                           "filter_work", "packed_r", "accumulator")}
    ddr = modules["kernel"].findall("./MEMORYMAP/MEMRANGE")
    require({r.get("MASTERBUSINTERFACE") for r in ddr} == masters and all(
        (r.get("INSTANCE"), r.get("SLAVEBUSINTERFACE"), hwh_integer(r.attrib["BASEVALUE"]),
         hwh_integer(r.attrib["HIGHVALUE"])) == ("ps", "S_AXI_HP0_FPD", 0, (1 << 30) - 1) for r in ddr),
        "SANM DDR range differs from XSA")
    irq = modules["ps"].find("./PORTS/PORT[@NAME='pl_ps_irq0']")
    source = modules["job"].find("./PORTS/PORT[@NAME='irq']")
    require(irq is not None and source is not None and irq.get("SIGNAME") == source.get("SIGNAME") and
            irq.get("LEFT") == irq.get("RIGHT") == "0" and irq.get("SENSITIVITY") == "LEVEL_HIGH",
            "SANM interrupt resource differs from XSA")
    return build.to_bytes(12, "little")
