import re
from collections import Counter

from sauna_bridge.klafs.models import Mode
from sauna_bridge.klafs.programs import parse_programs


def test_parses_all_21_programs(fixtures_dir):
    progs = parse_programs((fixtures_dir / "saunaapp.html").read_text())
    assert len(progs) == 21
    assert Counter(p.mode for p in progs) == {Mode.SAUNA: 8, Mode.SANARIUM: 8, Mode.INFRARED: 5}


def test_program_values(fixtures_dir):
    progs = {p.name: p for p in parse_programs((fixtures_dir / "saunaapp.html").read_text())}
    assert progs["Banja-Sauna"].temperature == 100 and progs["Banja-Sauna"].mode is Mode.SAUNA
    assert progs["Tropen"].hum_level == 10 and progs["Tropen"].mode is Mode.SANARIUM
    assert progs["Strong Recovery"].ir_level == 10 and progs["Strong Recovery"].mode is Mode.INFRARED
    assert re.fullmatch(r"[0-9a-f-]{36}", progs["Banja-Sauna"].id)


def test_empty_html_gives_empty_list():
    assert parse_programs("<html></html>") == []
