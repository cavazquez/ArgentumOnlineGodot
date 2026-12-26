"""El actor puede estar registrado y sin embargo no caber en pantalla."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from quest_target import free_tile, in_cast_view


class QuestTargetTests(unittest.TestCase):
    def test_mobile_target_can_leave_the_view_without_leaving_the_map(self):
        view = {"map": 2, "x": 25, "y": 56, "world_characters": {"10009": [21, 65, 9, 0]}}
        self.assertFalse(in_cast_view(view, 10009))
        self.assertFalse(in_cast_view(view, 10010))
        view.update(x=21, y=64)
        self.assertTrue(in_cast_view(view, 10009))
        view.update(map=1)
        self.assertFalse(in_cast_view(view, 10009))

    def test_avoid_blocked_occupied_water_and_map_edge(self):
        npc = {"x": "1", "y": "1"}
        unavailable = {(1, 2), (2, 1)}
        self.assertEqual(free_tile(npc, unavailable), (1, 3))
        self.assertIsNone(free_tile(npc, {(x, y) for x in range(1, 5) for y in range(1, 5)}))
