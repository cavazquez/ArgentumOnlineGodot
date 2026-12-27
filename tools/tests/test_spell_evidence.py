"""Rechaza el falso positivo de confirmar un cast sin aplicar su efecto."""

import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    "spell_evidence", Path(__file__).parents[1] / "spell_evidence.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class VisualInventoryTests(unittest.TestCase):
    def setUp(self):
        self.catalog = [
            {"id": 1, "name": "Visible", "min_skill": 5, "fx_grh": 2},
            {"id": 2, "name": "Sin gráfico", "min_skill": 20},
            {"id": 3, "name": "Restringido", "min_skill": 120},
        ]
        self.directions = {}
        for direction in ("a-to-b", "b-to-a"):
            cast = {"id": 1, "loops": 0, "target_actor": 8, "cast_confirmed": True, "expected_fx": 2}
            for role in ("caster", "peer"):
                event = {"fx": 2, "loops": 0, "char_index": 8}
                cast[role + "_fx_packets"] = [event]
                cast[role + "_frames"] = [dict(event, visible=True, playing=True, frame=i) for i in (0, 1)]
            self.directions[direction] = [
                cast,
                {"id": 2, "cast_confirmed": True, "expected_fx": 0},
                {"id": 3, "cast_confirmed": False, "expected_fx": 0, "caster_fx_packets": [], "peer_fx_packets": []},
            ]

    def test_separates_missing_art_from_restrictions(self):
        for row in module.visual_inventory(self.directions, self.catalog).values():
            self.assertEqual(row["counts"], dict(visible_on_both=1, without_fx=1, restricted=1))
            self.assertEqual(row["without_fx"][0]["id"], 2)

    def test_missing_or_wrong_frame_in_either_client_fails(self):
        for direction, rows in self.directions.items():
            for role in ("caster", "peer"):
                frames = rows[0][role + "_frames"]
                frame = frames.pop()
                with self.assertRaisesRegex(ValueError, direction + ".*" + role):
                    module.visual_inventory(self.directions, self.catalog)
                frames.append(dict(frame, char_index=9))
                with self.assertRaisesRegex(ValueError, direction + ".*" + role):
                    module.visual_inventory(self.directions, self.catalog)
                frames[-1] = frame

    def test_campaign_rejects_missing_effect_and_animated_rejection(self):
        with self.assertRaisesRegex(ValueError, "sin FX"):
            module.require_complete_effects(module.visual_inventory(self.directions, self.catalog))
        self.directions["a-to-b"][-1]["peer_fx_packets"].append({"fx": 3})
        with self.assertRaisesRegex(ValueError, "rechazo con FX en peer"):
            module.visual_inventory(self.directions, self.catalog)

    def test_summon_needs_each_actor_once_and_moving_in_both_views(self):
        cast = self.directions["a-to-b"][0]
        spell = {"invokes": True}
        cast["pets"] = [{"char_index": "8"}, {"char_index": "9"}]
        self.assertTrue(module.visual_failures(cast, spell))
        warp = {"warps_pet": True}
        self.assertFalse(module.visual_failures(cast, warp))
        cast["peer_fx_packets"][0]["char_index"] = 9
        self.assertTrue(module.visual_failures(cast, warp))
        cast["peer_fx_packets"][0]["char_index"] = 8
        for role in ("caster", "peer"):
            packets = cast[role + "_fx_packets"]
            frames = cast[role + "_frames"]
            packets.append(dict(packets[0], char_index=9))
            frames.extend([dict(frame, char_index=9) for frame in frames])
        self.assertFalse(module.visual_failures(cast, spell))
        packets.append(packets[0])
        self.assertTrue(module.visual_failures(cast, spell))
        packets.pop()
        frames[-1]["frame"] = 0
        self.assertTrue(module.visual_failures(cast, spell))

    def test_false_success_and_repeated_id_fail(self):
        rows = self.directions["b-to-a"]
        rows[-1]["cast_confirmed"] = True
        with self.assertRaisesRegex(ValueError, "lanzamiento"):
            module.visual_inventory(self.directions, self.catalog)
        rows[-1] = rows[0]
        with self.assertRaisesRegex(ValueError, "repetido"):
            module.visual_inventory(self.directions, self.catalog)


class SpellEffectEvidenceTests(unittest.TestCase):
    def row(self):
        return {
            "cast_confirmed": True,
            "captured_at": 100,
            "state_before": {
                1: {"min_mana": "100", "min_hp": "100"},
                2: {"min_hp": "50"},
            },
            "state_after": {
                1: {"min_mana": "90", "min_hp": "100"},
                2: {"min_hp": "50"},
            },
        }

    def test_ack_without_damage_is_not_accepted(self):
        row = self.row()
        spell = {"id": 2, "min_damage": 2}
        self.assertTrue(module.check_effects(row, spell))
        row["state_after"][2]["min_hp"] = "40"
        self.assertFalse(module.check_effects(row, spell))

    def test_buff_requires_real_modifier_and_preserves_base(self):
        row = self.row()
        spell = {"id": 20, "increases_strength": True}
        row["attributes_before"] = {2: {"strength": "20"}}
        row["attributes_after"] = {2: {"strength": "20"}}
        self.assertTrue(module.check_effects(row, spell))
        row["attributes_after"][2].update(
            strength_modifier_value="3", strength_modifier_until="500"
        )
        self.assertFalse(module.check_effects(row, spell))
        row["attributes_after"][2]["strength"] = "23"
        self.assertTrue(module.check_effects(row, spell))

    def test_hunger_requires_resource_change(self):
        row = self.row()
        spell = {"id": 12}
        row["needs_before"] = {2: {"min_hunger": "100"}}
        row["needs_after"] = {2: {"min_hunger": "100"}}
        self.assertTrue(module.check_effects(row, spell))
        row["needs_after"][2]["min_hunger"] = "50"
        self.assertFalse(module.check_effects(row, spell))

    def test_reserved_cast_cannot_charge_mana(self):
        row = self.row()
        row["cast_confirmed"] = False
        self.assertTrue(module.check_effects(row, {"id": 22}))
        row["state_after"][1]["min_mana"] = "100"
        self.assertFalse(module.check_effects(row, {"id": 22}))

    def test_revive_and_drain_need_actual_hp_change(self):
        row = self.row()
        row["state_after"][2]["min_hp"] = "0"
        self.assertTrue(module.check_effects(row, {"id": 11, "revives": True}))
        row["state_after"][2]["min_hp"] = "10"
        self.assertFalse(module.check_effects(row, {"id": 11, "revives": True}))
        self.assertTrue(module.check_effects(row, {"id": 45, "min_damage": 5}))
        row["state_after"][1]["min_hp"] = "110"
        self.assertFalse(module.check_effects(row, {"id": 45, "min_damage": 5}))
