"""Dos muertes distintas, con agilidad base temporal y resurrecciones reales en R10."""

import importlib.util
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import Mock

spec = importlib.util.spec_from_file_location(
    "r10_life_cycle", Path(__file__).parents[1] / "r10_world.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class LifeCycleTests(unittest.TestCase):
    def exercise(self, *, extra_deaths=0, life_step=1):
        world = module.R10World(None, None, None, ["one", "two"], [], None)
        world.ids = {1: 11, 2: 22}
        stats = {"life_id": "4", "deaths": "9", "min_hp": "1000"}
        attrs = {"agility": "74"}
        priest = {"npc_id": "81", "x": "24", "y": "49"}
        rows = {"player:22:user_stats": stats, "player:22:stats": attrs, "npc:priest": priest}
        store = SimpleNamespace(
            hget=lambda key, field: rows[key].get(field),
            hgetall=lambda key: rows[key].copy(),
            scan_iter=lambda pattern: ["npc:priest"],
        )

        def encounter(_store, _locations, name, primary, companion, **kwargs):
            self.assertEqual((name, primary, companion), ("death", 2, 1))
            self.assertEqual(kwargs["stats"], {2: {"min_hp": 1}})
            self.assertEqual(kwargs["attrs"], {2: {"agility": 10}})
            attrs.update(kwargs["attrs"][2])
            stats.update(min_hp="0", death_state="complete", death_event="event-" + stats["life_id"],
                         deaths=str(int(stats["deaths"]) + 1 + extra_deaths))
            return {2: (1, 21, 42)}

        def command(index, op, **kwargs):
            if op == "snapshot":
                return {"appearance": [1, 29]}
            if op in ("cast", "click"):
                stats.update(min_hp="1000", death_state="alive",
                             life_id=str(int(stats["life_id"]) + life_step))

        def relocate(_store, positions, **kwargs):
            if 2 in positions:
                attrs.update(kwargs["attrs"][2])

        world.command, world.encounter, world.relocate = command, encounter, relocate
        world.wait = lambda predicate, label: self.assertTrue(predicate(), label)
        world.view, world.save = Mock(), Mock()
        world.life_cycle(store, {})
        self.assertEqual(attrs["agility"], 74)
        evidence = world.steps[-1]["observations"]["resurrections"]
        self.assertEqual([(e["method"], e["life_after"], e["deaths_after"]) for e in evidence],
                         [("spell", 5, 10), ("priest", 6, 11)])

    def test_counter_and_generation_are_independent_and_agility_is_restored(self):
        self.exercise()

    def test_duplicate_death_fails(self):
        with self.assertRaisesRegex(RuntimeError, "muerte duplicada"):
            self.exercise(extra_deaths=1)

    def test_skipped_life_fails(self):
        with self.assertRaisesRegex(AssertionError, "resurrección"):
            self.exercise(life_step=2)
