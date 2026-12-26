"""Selección de un blanco móvil dentro del mapa visible de la prueba de misiones."""


def in_cast_view(view, actor):
    # El registro del mundo incluye NPC que quedan fuera de la cámara de 800x600.
    target = view["world_characters"].get(str(actor))
    return bool(
        target and view["map"] == 2
        and abs(target[0] - view["x"]) <= 4
        and abs(target[1] - view["y"]) <= 4
    )


def free_tile(npc, unavailable):
    x, y = int(npc["x"]), int(npc["y"])
    for radius in range(1, 4):
        for dx in range(-radius, radius + 1):
            for dy in range(-radius, radius + 1):
                if abs(dx) + abs(dy) != radius:
                    continue
                tile = x + dx, y + dy
                if all(1 <= n <= 100 for n in tile) and tile not in unavailable:
                    return tile
    return None
