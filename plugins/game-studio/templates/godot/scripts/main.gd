extends Node2D
## Entry scene. Must print BOOT_OK once initialised: `gs run check` relies on it.


func _ready() -> void:
	print("BOOT_OK")
