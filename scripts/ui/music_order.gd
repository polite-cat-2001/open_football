class_name MusicOrder
extends RefCounted
# Shuffled playlist cursor: one pass through every track, a fresh shuffle per
# pass, and never the same track twice in a row across the seam.

var order: Array[int] = []
var index := 0


func reset(count: int, rng: RandomNumberGenerator, avoid := -1) -> void:
	order.clear()
	for i in count:
		order.append(i)
	for i in range(order.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var swap := order[i]
		order[i] = order[j]
		order[j] = swap
	if order.size() > 1 and order[0] == avoid:
		var first := order[0]
		order[0] = order[1]
		order[1] = first
	index = 0


func current() -> int:
	return order[index] if index >= 0 and index < order.size() else -1


func advance(count: int, rng: RandomNumberGenerator) -> int:
	var last := current()
	index += 1
	if index >= order.size():
		reset(count, rng, last)
	return current()
