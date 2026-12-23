class_name HitCountHealthComponent extends HealthComponent
## Health counted in hits: every hit takes exactly 1 health, whatever its damage. For trees and
## other immovable objects with a very low max health (e.g. 3 = falls on the third hit).
## Swap it in by setting the HealthComponent node's script in the entity's scene.

func hurt(amount: float) -> void:
	if amount <= 0.0:
		return
	super(1.0)
