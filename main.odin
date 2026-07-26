package game

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

WORLD_PIXEL_WIDTH :: 320
WORLD_PIXEL_HEIGHT :: 180

WINDOW_WIDTH :: 1920
WINDOW_HEIGHT :: 1080

GAME_TITLE :: "Baboom!"

GAME_SIZE_MB :: 2
LEVEL_SIZE_MB :: 2

// Player constants
PLAYER_WIDTH :: 20
PLAYER_HEIGHT :: 22
PLAYER_COLLIDER_OFFSET :: 1.5 // for both height and width

MAX_RUN_SPEED :: 150
RUN_ACCELERATION_SPEED :: 30
GROUND_FRICTION_SPEED :: 100
MAX_STRAFE_SPEED :: 170
STRAFE_ACCELERATION_SPEED :: 8
AIR_FRICTION_SPEED :: 8
KNOCKBACK_FRICTION_SPEED :: 2
GROUNDED_EXPLOSION_DAMPEN :: 1
JUMP_SPEED :: -200
REBOUNCE_SPEED :: -75
MAX_FALL_SPEED :: 400
GRAVITY :: 580
STEP_SOUND_COOLDOWN_SEC :: 0.25

MAX_ROCKETS :: 25
ROCKET_COLLIDER_RADIUS :: 5
ROCKET_OFFSCREEN_LOC :: rl.Vector2{-1000, -1000}
ROCKET_COOLDOWN_SEC :: 0.3
ROCKET_SPEED :: 250
ROCKET_WIDTH :: 8
ROCKET_HEIGHT :: 16
ROCKET_OFFSET_X :: 4

EXPLOSION_SIZE :: 32
EXPLOSION_BLAST_RADIUS :: 25 + 8
EXPLOSION_STRENGTH :: 175

CAMERA_LERP_WEIGHT :: 0.3
FALLBACK_FLOOR_HEIGHT :: 500

LEVEL_TILES_WIDTH :: 100
LEVEL_TILES_HEIGHT :: 100

TILESET_WIDTH :: 4
TILESET_HEIGHT :: 3

TILE_SIZE :: 16

Animation :: struct {
	stopped:           bool,
	frame_duration:    f32,
	frame_accumulator: f32,
	current_frame:     i32,
	// Always assume the sprites are in one continuous row
	total_frames:      i32,
	frame_width:       i32,
	frame_height:      i32,
	sprite_key:        string,
	loop:              bool,
}

Player :: struct {
	using pos:        rl.Vector2,
	vel:              rl.Vector2,
	sprite_flipped:   bool,
	animations:       map[string]Animation,
	current_anim_key: string,
	collider:         rl.Rectangle,
	fired_time:       time.Time,
	walk_sound_time:  time.Time,
}

Rocket :: struct {
	using pos:    rl.Vector2,
	vel:          rl.Vector2,
	rotation_deg: f32,
}

Explosion :: struct {
	using pos: rl.Vector2,
	anim:      Animation,
	ended:     bool,
}

Level :: struct {
	tiles:            [LEVEL_TILES_WIDTH][LEVEL_TILES_HEIGHT]Tile,
	width:            int, // len is measured in int (not i32)
	height:           int, // len is measured in int (not i32)
	background_index: i32,
	exit:             rl.Rectangle,
	player_spawn:     rl.Vector2,
	ammo:             i32,
}

LevelMeta :: struct {
	template:         string,
	max_ammo:         i32,
	background_index: i32,
}

GameState :: struct {
	frames:          i32,
	fixed_steps:     i32,
	player:          Player,
	level:           Level,
	level_index:     i32,
	level_templates: []LevelMeta,
	camera:          rl.Camera2D,
	rockets:         [MAX_ROCKETS]Rocket,
	rocket_index:    i32,
	explosions:      [MAX_ROCKETS]Explosion,
	explosion_index: i32,
}

Tile :: struct {
	tile_type:     TileType,
	collider:      bool,
	texture_index: i32,
}

TileType :: enum {
	Empty, // 0th spot for default when match fails
	Grass,
	Stone,
	RocketBarrier,
	PlayerBarrier,
	Target,
	Spike,
}

Assets :: struct {
	sounds:   map[string]rl.Sound,
	textures: map[string]rl.Texture2D,
}

gs: ^GameState
game_alloc: mem.Allocator
level_alloc: mem.Allocator

assets: Assets

rune_to_tile_map: map[rune]TileType
tile_map: map[TileType]Tile

debug_rec := rl.Rectangle{}

update :: proc(dt: f32) {
	p := &gs.player
	player_center := (p.pos + PLAYER_COLLIDER_OFFSET) + {PLAYER_WIDTH / 2, PLAYER_HEIGHT / 2}
	tiles := gs.level.tiles

	h_friction_speed: f32
	h_acceleration_speed: f32
	h_input_speed: f32
	knockback_velocity: rl.Vector2

	use_knockback_friction: bool
	should_jump: bool
	should_fire: bool
	input_dir_x: f32 = 0

	if rl.IsKeyDown(rl.KeyboardKey.A) {
		input_dir_x -= 1
	}
	if rl.IsKeyDown(rl.KeyboardKey.D) {
		input_dir_x += 1
	}
	if rl.IsKeyDown(rl.KeyboardKey.SPACE) {
		should_jump = true
	}
	if rl.IsMouseButtonPressed(rl.MouseButton.LEFT) {
		should_fire = true
	}
	if rl.IsKeyPressed(rl.KeyboardKey.R) {
		load_level(gs.level_index)
	}

	// Handle rocket logic
	cooldown_finished :=
		time.duration_seconds(time.diff(p.fired_time, time.now())) >= ROCKET_COOLDOWN_SEC

	if should_fire && cooldown_finished && gs.level.ammo <= 0 {
		p.fired_time = time.now()
		play_sound_rand("empty")
	}
	if should_fire && cooldown_finished && gs.level.ammo > 0 {
		// FIRE ROCKET!
		gs.level.ammo -= 1
		rocket := &gs.rockets[gs.rocket_index]
		gs.rocket_index += 1
		gs.rocket_index %= MAX_ROCKETS

		rocket.pos = player_center

		mouse_screen_pos := rl.GetMousePosition()
		mouse_world_pos := get_screen_to_world(mouse_screen_pos)
		aim_vec := rl.Vector2Normalize(mouse_world_pos - player_center)
		angle_rad := rl.Vector2LineAngle({0, 0}, aim_vec)

		rocket.rotation_deg = -math.to_degrees(angle_rad) + 90 // flip because Y going down is positive
		rocket.vel = aim_vec * ROCKET_SPEED

		p.fired_time = time.now()
		play_sound_rand("fire")
	}

	for &r in gs.rockets {
		if r.vel == {0, 0} do continue
		r.pos += r.vel * dt
		r_row, r_col := get_tile_coords_from_pos(r.pos)
		for i: i32 = 0; i < 3; i += 1 {
			for j: i32 = 0; j < 3; j += 1 {
				row := r_row + i - 1
				col := r_col + j - 1
				if row < 0 || row >= LEVEL_TILES_HEIGHT || col < 0 || col >= LEVEL_TILES_WIDTH do continue
				tile := tiles[row][col]
				if tile.collider == false do continue

				if tile.tile_type == .PlayerBarrier do continue

				tile_rec := rl.Rectangle {
					cast(f32)col * TILE_SIZE,
					cast(f32)row * TILE_SIZE,
					TILE_SIZE,
					TILE_SIZE,
				}
				if rl.CheckCollisionCircleRec(r.pos, ROCKET_COLLIDER_RADIUS, tile_rec) {
					debug_rec = tile_rec
					ex := &gs.explosions[gs.explosion_index]
					gs.explosion_index += 1
					gs.explosion_index %= MAX_ROCKETS
					ex.pos = r.pos

					// TODO: clean this up a bit
					ex.anim.current_frame = 0
					ex.anim.frame_accumulator = 0
					ex.anim.stopped = false
					ex.ended = false
					play_sound_rand("explosion")

					r.pos = ROCKET_OFFSCREEN_LOC
					r.vel = {0, 0}

					// Knockback player
					knockback_vec := player_center - ex.pos
					knockback_velocity =
						rl.Vector2Normalize(knockback_vec) * EXPLOSION_STRENGTH if rl.Vector2Length(knockback_vec) <= EXPLOSION_BLAST_RADIUS else 0
				}
			}
		}
	}

	// Handle player movement
	player_on_floor := is_collider_on_floor(p.collider)
	if player_on_floor {
		h_friction_speed = GROUND_FRICTION_SPEED
		h_input_speed = MAX_RUN_SPEED
		h_acceleration_speed = RUN_ACCELERATION_SPEED
	} else {
		h_friction_speed = AIR_FRICTION_SPEED
		h_input_speed = MAX_STRAFE_SPEED
		h_acceleration_speed = STRAFE_ACCELERATION_SPEED
	}

	p.vel.y += GRAVITY * dt

	if player_on_floor {
		use_knockback_friction = false
	} else if p.vel.x * input_dir_x < 0 { 	// Player is inputting opposite to current velocity
		use_knockback_friction = false
	} else if input_dir_x == 0 {
		use_knockback_friction = false
	} else {
		use_knockback_friction = true
	}

	if use_knockback_friction {
		h_friction_speed = KNOCKBACK_FRICTION_SPEED
	}

	if input_dir_x != 0 {
		p.vel.x = biased_move_toward(
			p.vel.x,
			h_input_speed * input_dir_x,
			h_acceleration_speed,
			h_friction_speed,
		)
	} else {
		p.vel.x = move_toward(p.vel.x, 0, h_friction_speed)
	}

	if should_jump && player_on_floor {
		p.vel.y = JUMP_SPEED
		play_sound_rand("jump")
	}

	// Cap fall speed
	p.vel.y = min(MAX_FALL_SPEED, p.vel.y)

	if knockback_velocity.y < 0 && p.vel.y > 0 && !player_on_floor {
		p.vel.y = REBOUNCE_SPEED
	}
	p.vel += knockback_velocity

	if player_on_floor {
		p.vel.y = min(p.vel.y, 0)
	}

	// Handle all appropriate collisions here
	/*
        Check in a 3x3 area around the players collider
        .....
        .xxx.
        .xpx.
        .xxx.
        .....
    */

	handle_collision :: proc(p: ^Player, axis: string) {
		tiles := gs.level.tiles

		col_row, col_col := get_tile_coords_from_pos(
		{p.collider.x + p.collider.width / 2, p.collider.y + p.collider.height / 2}, // Use center of collider
		)
		for i: i32 = 0; i < 3; i += 1 {
			for j: i32 = 0; j < 3; j += 1 {
				row := col_row + i - 1
				col := col_col + j - 1
				if row < 0 || row >= LEVEL_TILES_HEIGHT || col < 0 || col >= LEVEL_TILES_WIDTH do continue
				tile := tiles[row][col]
				if tile.collider == false do continue

				tile_rec := rl.Rectangle {
					cast(f32)col * TILE_SIZE,
					cast(f32)row * TILE_SIZE,
					TILE_SIZE,
					TILE_SIZE,
				}

				// Handle special tiles
				#partial switch tile.tile_type {
				case .RocketBarrier:
					continue
				case .Spike:
					if rl.CheckCollisionRecs(p.collider, tile_rec) {
						load_level(gs.level_index)
						play_sound_rand("hurt")
					}
				}

				res_vec := get_collision_resolution(p.collider, tile_rec)

				// Immediately resolve the collision
				if axis == "x" {
					p.x += res_vec.x
					p.collider.x = p.x + PLAYER_COLLIDER_OFFSET

					// Reset vel if collision occurred
					if res_vec.x != 0 do p.vel.x = 0
				} else if axis == "y" {
					p.y += res_vec.y
					p.collider.y = p.y + PLAYER_COLLIDER_OFFSET

					// Reset vel if collision occurred
					if res_vec.y != 0 do p.vel.y = 0
				}
			}
		}
	}
	p.x += p.vel.x * dt
	p.collider.x = p.x + PLAYER_COLLIDER_OFFSET
	handle_collision(p, "x")
	p.y += p.vel.y * dt
	p.collider.y = p.y + PLAYER_COLLIDER_OFFSET
	handle_collision(p, "y")

	if input_dir_x != 0 &&
	   player_on_floor &&
	   time.duration_seconds(time.diff(p.walk_sound_time, time.now())) >=
		   STEP_SOUND_COOLDOWN_SEC &&
	   p.vel.x != 0 {
		play_sound_rand("step")
		p.walk_sound_time = time.now()
	}

	// Handle exit level logic
	if rl.CheckCollisionRecs(p.collider, gs.level.exit) && rl.IsKeyPressed(rl.KeyboardKey.E) {
		gs.level_index += 1
		gs.level_index %= cast(i32)len(gs.level_templates)
		load_level(gs.level_index)
		play_sound_rand("finish_level")
	}

	// Handle drawing logic
	if input_dir_x > 0 {
		p.sprite_flipped = false
	} else if input_dir_x < 0 {
		p.sprite_flipped = true
	}
	if !player_on_floor {
		p.current_anim_key = "fly"
	} else if p.vel.x != 0 {
		p.current_anim_key = "move"
	} else {
		p.current_anim_key = "idle"
	}
	p_anim := &p.animations[p.current_anim_key]
	update_animation(p_anim, dt)

	// Handle explosions
	for &ex in gs.explosions {
		if ex.ended do continue
		update_animation(&ex.anim, dt)
		if ex.anim.stopped {
			ex.ended = true
			ex.pos = ROCKET_OFFSCREEN_LOC
		}
	}

	// Update camera
	c := &gs.camera
	c.target.x = math.floor(lerp(c.target.x, p.pos.x, CAMERA_LERP_WEIGHT))
	c.target.y = math.floor(lerp(c.target.y, p.pos.y, CAMERA_LERP_WEIGHT))
}

draw :: proc(dt: f32) {
	level := gs.level

	// Draw background
	backgrounds := [2]rl.Rectangle{get_texture_rec(4), get_texture_rec(5)}
	for i := -LEVEL_TILES_WIDTH; i < LEVEL_TILES_WIDTH * 2; i += 1 {
		for j := -LEVEL_TILES_HEIGHT; j < LEVEL_TILES_HEIGHT; j += 1 {
			rl.DrawTextureRec(
				assets.textures["tileset.png"],
				backgrounds[level.background_index],
				rl.Vector2{cast(f32)i * TILE_SIZE, cast(f32)j * TILE_SIZE},
				rl.WHITE,
			)
		}
	}
	// Draw tiles
	for row, i in level.tiles {
		if i >= level.height {
			break
		}
		for col, j in row {
			if j >= level.width {
				break
			}
			if col.texture_index == -1 do continue
			rl.DrawTextureRec(
				assets.textures["tileset.png"],
				get_texture_rec(col.texture_index),
				rl.Vector2{cast(f32)j * TILE_SIZE, cast(f32)i * TILE_SIZE},
				rl.WHITE,
			)
		}
	}

	// Draw exit
	rl.DrawTexturePro(
		assets.textures["tileset.png"],
		{2 * TILE_SIZE, 1 * TILE_SIZE, 2 * TILE_SIZE, 2 * TILE_SIZE},
		level.exit,
		0,
		0,
		rl.WHITE,
	)

	// Draw player
	p := gs.player
	p_anim := p.animations[p.current_anim_key]
	draw_animation(p_anim, p.pos, p.sprite_flipped)

	// Draw rocket launcher
	player_center := (p.pos + PLAYER_COLLIDER_OFFSET) + {PLAYER_WIDTH / 2, PLAYER_HEIGHT / 2}
	mouse_screen_pos := rl.GetMousePosition()
	mouse_world_pos := get_screen_to_world(mouse_screen_pos)
	aim_vec := rl.Vector2Normalize(mouse_world_pos - player_center)
	angle_rad := rl.Vector2LineAngle({0, 0}, aim_vec)
	rotation := -math.to_degrees(angle_rad) // flip because Y going down is positive
	rl.DrawTexturePro(
		assets.textures["rocket_launcher.png"],
		{0, 0, 16, 16 if math.abs(rotation) < 90 else -16},
		{p.pos.x + (8 if p.sprite_flipped else 14), p.pos.y + 15, -16, 16},
		{8, 8},
		rotation,
		rl.WHITE,
	)

	// Draw rockets!
	for r in gs.rockets {
		rl.DrawTexturePro(
			assets.textures["rocket.png"],
			rl.Rectangle{ROCKET_OFFSET_X, 0, ROCKET_WIDTH, ROCKET_HEIGHT},
			rl.Rectangle{r.pos.x, r.pos.y, ROCKET_WIDTH, ROCKET_HEIGHT},
			rl.Vector2{ROCKET_WIDTH / 2, ROCKET_HEIGHT / 2},
			r.rotation_deg,
			rl.WHITE,
		)
	}

	// Draw explosions
	for ex in gs.explosions {
		draw_animation(ex.anim, ex.pos - EXPLOSION_SIZE / 2, false)
		when ODIN_DEBUG {
			rl.DrawCircleLines(
				cast(i32)ex.pos.x,
				cast(i32)ex.pos.y,
				EXPLOSION_BLAST_RADIUS,
				rl.GOLD,
			)
		}
	}

	// Instructions on level 1
	if gs.level_index == 0 {
		rl.DrawText(
			"Press 'e' in front of the level exit",
			TILE_SIZE * 4,
			TILE_SIZE * 7.5,
			6,
			rl.BLACK,
		)
	} else if gs.level_index == 3 {
		rl.DrawText(
			"Press 'r' to restart the level",
			TILE_SIZE * 6,
			TILE_SIZE * 14,
			6,
			rl.RAYWHITE,
		)
	} else if gs.level_index == 4 {
		rl.DrawText(
			"Rockets will go right through blue blocks, but you won't!",
			TILE_SIZE * 9,
			TILE_SIZE * 15,
			6,
			rl.BLACK,
		)
	}

	// DEBUG Draw collider
	when ODIN_DEBUG {
		// Player collider
		rl.DrawRectangleLinesEx(p.collider, 2, rl.GREEN)
		// Floor colliders
		is_collider_on_floor(p.collider)
		// Rocket colliders
		for r in gs.rockets {
			rl.DrawCircleLines(
				cast(i32)r.pos.x,
				cast(i32)r.pos.y,
				ROCKET_COLLIDER_RADIUS,
				rl.PURPLE,
			)
		}
		rl.DrawRectangleLinesEx(debug_rec, 2, rl.YELLOW)
		rl.DrawRectangleLinesEx(level.exit, 2, rl.RAYWHITE)
	}
}

draw_ui :: proc(dt: f32) {
	UI_CENTER_POINT := rl.Vector2{cast(f32)WORLD_PIXEL_WIDTH / 2, cast(f32)WORLD_PIXEL_HEIGHT - 20}
	SPACING: i32 = 24

	start := UI_CENTER_POINT - {f32((gs.level.ammo - 1) * SPACING) / 2, 0}
	for i: i32 = 0; i < gs.level.ammo; i += 1 {
		rl.DrawTextureV(
			assets.textures["rocket_icon.png"],
			start + {f32(SPACING * i), 0},
			rl.WHITE,
		)
	}
}

// Give "explosion" to play "explosion_n.wav"
play_sound_rand :: proc(name: string) {
	i := 0
	for {
		path := fmt.tprintf("%s_%d.wav", name, i)
		sound, ok := assets.sounds[path]
		if !ok {
			break
		}
		i += 1
	}

	if i == 0 {
		rl.PlaySound(assets.sounds[fmt.tprintf("%s.wav", name)])
		return
	}

	i = rand.int_range(0, i)
	path := fmt.tprintf("%s_%d.wav", name, i)

	rl.PlaySound(assets.sounds[path])
}

get_screen_to_world :: proc(screen_pos: rl.Vector2) -> rl.Vector2 {
	// Divide by the amount the render target is being upscaled
	x_scale: f32 = cast(f32)WORLD_PIXEL_WIDTH / WINDOW_WIDTH
	y_scale: f32 = cast(f32)WORLD_PIXEL_HEIGHT / WINDOW_HEIGHT

	render_pos := screen_pos * {x_scale, y_scale}
	return rl.GetScreenToWorld2D(render_pos, gs.camera)
}

get_texture_rec :: proc(index: i32) -> rl.Rectangle {
	if index < 0 {
		return rl.Rectangle{}
	}
	return rl.Rectangle {
		cast(f32)(index % TILESET_WIDTH) * TILE_SIZE,
		cast(f32)(index / TILESET_WIDTH) * TILE_SIZE,
		TILE_SIZE,
		TILE_SIZE,
	}
}

load_level :: proc(index: i32) {
	level_meta := gs.level_templates[index]
	temp := level_meta.template
	temp = strings.trim_prefix(temp, "\n")
	temp = strings.trim_suffix(temp, "\n")
	temp = strings.to_lower(temp)
	rows := strings.split(temp, "\n")

	level := Level{}
	tiles := [LEVEL_TILES_WIDTH][LEVEL_TILES_HEIGHT]Tile{}
	for row, i in tiles {
		for _, j in row {
			tiles[j][i] = Tile {
				texture_index = -1, // Prefill with -1 because 0 is a valid value
			}
		}
	}

	level.height = len(rows)
	level.width = 0
	for row, i in rows {
		level.width = max(level.width, len(row))
		for col, j in row {
			switch col {
			case '0':
				level.player_spawn = rl.Vector2{cast(f32)j * TILE_SIZE, cast(f32)i * TILE_SIZE}
			case '9':
				level.exit = rl.Rectangle {
					cast(f32)(j - 1) * TILE_SIZE,
					cast(f32)(i - 1) * TILE_SIZE,
					TILE_SIZE * 2,
					TILE_SIZE * 2,
				}
			}
			tile_type, ok := rune_to_tile_map[col]
			if !ok {
				tile_type = .Empty
			}
			tiles[i][j] = tile_map[tile_type]
		}
	}
	level.tiles = tiles
	level.background_index = (index & 1)
	level.ammo = level_meta.max_ammo
	gs.level = level

	gs.player.pos = level.player_spawn
}

get_collision_resolution :: proc(moving, static: rl.Rectangle) -> rl.Vector2 {
	col_rec := rl.GetCollisionRec(moving, static)
	if col_rec.width < col_rec.height { 	// resolve collision by moving the shortest distance possible
		return {col_rec.width if moving.x > static.x else -col_rec.width, 0}
	} else {
		return {0, col_rec.height if moving.y > static.y else -col_rec.height}
	}
}

is_collider_on_floor :: proc(rec: rl.Rectangle) -> bool {
	BUFFER: f32 = 0.1 // Extra space to detect overlap beneath player
	tiles := gs.level.tiles

	/* Check the three tile spaces under a players pos
       P
    --XXX---
    */
	rec := rec
	rec.y += BUFFER
	row := i32((rec.y + rec.height) / TILE_SIZE)
	col := i32((rec.x + rec.width / 2) / TILE_SIZE)

	for i: i32 = 0; i < 3; i += 1 {
		t := i + col - 1
		if row < 0 || row > LEVEL_TILES_HEIGHT || t < 0 || t > LEVEL_TILES_WIDTH do continue // if out of bounds

		tile := tiles[row][t]
		if tile.collider == false do continue // if tiles aren't collidable

		#partial switch tile.tile_type {
		case .RocketBarrier:
			continue
		case .Spike:
			continue
		}

		if rl.CheckCollisionRecs(
			rec,
			rl.Rectangle{cast(f32)t * TILE_SIZE, cast(f32)row * TILE_SIZE, TILE_SIZE, TILE_SIZE},
		) {
			when ODIN_DEBUG {
				rl.DrawRectangleLinesEx(
					rl.Rectangle {
						cast(f32)t * TILE_SIZE,
						cast(f32)row * TILE_SIZE,
						TILE_SIZE,
						TILE_SIZE,
					},
					2,
					rl.RED,
				)
				rl.DrawRectangleLinesEx(rec, 2, rl.PURPLE)
			}
			return true // if any of the them are in collision, return true
		}
	}

	if rec.y >= FALLBACK_FLOOR_HEIGHT {
		return true
	}
	return false
}

get_tile_coords_from_pos :: proc(pos: rl.Vector2) -> (row, col: i32) {
	tiles := gs.level.tiles
	row = i32(pos.y / TILE_SIZE)
	col = i32(pos.x / TILE_SIZE)
	if row < 0 || row > LEVEL_TILES_HEIGHT || col < 0 || col > LEVEL_TILES_WIDTH {
		return -1, -1
	}
	return row, col
}

// Moves toward value, but with different speeds depending on direction.
// Note: The logic is flipped in the negatives.
// inc_delta: The delta used when the value is increasing.
// dec_delta: The delta used when the value is decreasing.
biased_move_toward :: proc(from, to, inc_delta, dec_delta: f32) -> f32 {
	delta := inc_delta if (to > 0 && from < to) || (to < 0 && from > to) else dec_delta
	return move_toward(from, to, delta)
}

move_toward :: proc(from, to, delta: f32) -> f32 {
	backwards := to < from
	delta := -delta if backwards else delta
	if backwards {
		return max(from + delta, to)
	} else {
		return min(from + delta, to)
	}
}

lerp :: proc(from, to, weight: f32) -> f32 {
	backwards := from < to
	if backwards {
		return from - (from - to) * weight
	} else {
		return from + (to - from) * weight
	}
}

update_animation :: proc(a: ^Animation, dt: f32) {
	if a.stopped == true {
		return
	}
	a.frame_accumulator += dt
	for a.frame_accumulator >= a.frame_duration {
		a.current_frame += 1
		if a.current_frame == a.total_frames && a.loop == false { 	// stop the animation if not looping
			a.stopped = true
			return
		}
		a.current_frame %= a.total_frames
		a.frame_accumulator -= a.frame_duration
	}
}

draw_animation :: proc(a: Animation, pos: rl.Vector2, flip: bool) {
	pos := rl.Vector2{math.floor(pos.x), math.floor(pos.y)}
	rl.DrawTextureRec(
		assets.textures[a.sprite_key],
		rl.Rectangle {
			cast(f32)(a.current_frame * a.frame_width),
			0,
			-cast(f32)a.frame_width if flip else cast(f32)a.frame_width,
			cast(f32)a.frame_height,
		},
		pos,
		rl.WHITE,
	)
}

// Modified code from GingerBill's stream: https://www.youtube.com/watch?v=B9kSV2TaKpw
load_asset_directory :: proc() -> Assets {
	textures := make(map[string]rl.Texture2D, game_alloc)
	sounds := make(map[string]rl.Sound, game_alloc)

	texture_pattern := "assets/textures/*.png"
	sound_pattern := "assets/sounds/*.wav"

	matches, _ := filepath.glob(texture_pattern, context.temp_allocator)
	for match in matches {
		index := strings.last_index_any(match, `/\`) // finds leaf
		path := strings.clone(match[index + 1:])
		textures[path] = rl.LoadTexture(fmt.ctprintf("%s", match))
	}
	matches, _ = filepath.glob(sound_pattern, context.temp_allocator)
	for match in matches {
		index := strings.last_index_any(match, `/\`)
		path := strings.clone(match[index + 1:])
		sounds[path] = rl.LoadSound(fmt.ctprintf("%s", match))
	}

	return Assets{textures = textures, sounds = sounds}
}
unload_asset_directory :: proc() {
	for path, tex in assets.textures {
		delete(path)
		rl.UnloadTexture(tex)
	}
	for path, sou in assets.sounds {
		delete(path)
		rl.UnloadSound(sou)
	}
}

main :: proc() {
	// Init game memory and load assets
	game_state_arena: mem.Arena // does the allocations
	game_state_mem := make([]byte, GAME_SIZE_MB * mem.Megabyte)
	mem.arena_init(&game_state_arena, game_state_mem)
	defer delete(game_state_mem)
	game_alloc = mem.arena_allocator(&game_state_arena) // necessary to be passed into any allocator param

	level_arena: mem.Arena
	level_mem := make([]byte, LEVEL_SIZE_MB * mem.Megabyte)
	mem.arena_init(&level_arena, level_mem)
	defer delete(level_mem)
	level_alloc = mem.arena_allocator(&level_arena)

	gs = new(GameState, game_alloc)

	rl.InitWindow(WINDOW_WIDTH, WINDOW_HEIGHT, GAME_TITLE)
	defer rl.CloseWindow()
	rl.SetTargetFPS(60)

	rl.InitAudioDevice()
	rl.SetMasterVolume(0.5)

	assets = load_asset_directory()

	// Load music
	music := rl.LoadMusicStream("assets/music/baboom_music.wav")
	defer rl.UnloadMusicStream(music)
	// rl.PlayMusicStream(music)

	rune_to_tile_map = make(map[rune]TileType, game_alloc)
	rune_to_tile_map['g'] = .Grass
	rune_to_tile_map['s'] = .Stone
	rune_to_tile_map['h'] = .Spike
	rune_to_tile_map['r'] = .RocketBarrier
	rune_to_tile_map['p'] = .PlayerBarrier
	rune_to_tile_map['t'] = .Target

	tile_map = make(map[TileType]Tile, game_alloc)
	tile_map[.Empty] = Tile {
		tile_type     = .Empty,
		collider      = false,
		texture_index = -1,
	}
	tile_map[.Grass] = Tile {
		tile_type     = .Grass,
		collider      = true,
		texture_index = 0,
	}
	tile_map[.Stone] = Tile {
		tile_type     = .Stone,
		collider      = true,
		texture_index = 3,
	}
	tile_map[.RocketBarrier] = Tile {
		tile_type     = .RocketBarrier,
		collider      = true,
		texture_index = 1,
	}
	tile_map[.PlayerBarrier] = Tile {
		tile_type     = .PlayerBarrier,
		collider      = true,
		texture_index = 2,
	}
	tile_map[.Target] = Tile {
		tile_type     = .Target,
		collider      = true,
		texture_index = 8,
	}
	tile_map[.Spike] = Tile {
		tile_type     = .Spike,
		collider      = true,
		texture_index = 9,
	}

	// Init player
	p := Player{}
	p_anims := make(map[string]Animation, game_alloc)
	p_anims["idle"] = Animation {
		frame_duration = 0.15,
		total_frames   = 5,
		frame_width    = 24,
		frame_height   = 24,
		sprite_key     = "player_idle.png",
		loop           = true,
	}
	p_anims["move"] = Animation {
		frame_duration = 0.075,
		total_frames   = 4,
		frame_width    = 24,
		frame_height   = 24,
		sprite_key     = "player_move.png",
		loop           = true,
	}
	p_anims["fly"] = Animation {
		frame_duration = 0.075,
		total_frames   = 2,
		frame_width    = 24,
		frame_height   = 24,
		sprite_key     = "player_fly.png",
		loop           = true,
	}
	p.current_anim_key = "idle"
	p.animations = p_anims
	p.collider = rl.Rectangle {
		p.x + PLAYER_COLLIDER_OFFSET,
		p.y + PLAYER_COLLIDER_OFFSET,
		PLAYER_WIDTH,
		PLAYER_HEIGHT,
	}
	p.fired_time = time.now()
	gs.player = p

	// Init levels
	level_templates := []LevelMeta {
		LevelMeta {
			template = `
  sssgggg gggg       
 ssssssssssssssssss  
 ssss           ssss 
 sss             ssss
sss            9 ssss
sss          ssssssss
sss           ssssss 
 ss             sss  
sss              ss  
sss   0          ss  
 sgggggggggggggggss  
 ssssssssssssssssss  
  ssssssss   sss     			
`,
			max_ammo = 1,
		},
		LevelMeta {
			template = `                   
           ggggg     ggg             
     sssgggsssssgggggsssggggggggss   
   sssssssssssssssssssssssssssssssss 
   sssss        sssss          sssss 
  ssss          ss  s          sssss 
   ss            s               ss  
  sss                            ssss
sssss                            ssss
 ssss                            ss  
  sss                            ss  
   ss  0                 9       ss  
  sssgggggggghhhhhhggggggggggggggsss 
   sssssssssssssssssssssssssssssssss 
   ssssssssssssssssssssssssssssssss  
                sss     ss           
`,
			max_ammo = 0,
			background_index = 0,
		},
		LevelMeta {
			template = `
           gggggggg          ggg             
     sssgggssssssssggggggggggsssgggggss   
   ssssssssssssssssssssssssssssssssssssss 
   sssss   ssss                     sssss 
  ssss     sss                       sssss 
   ss       s                         ss  
  sss                                 ssss
sssss                                 ssss
 ssss                                 ss  
  sss                                 ss  
   ss  0                         9    ss  
  sssgggggggghhhhhhhhhhhhhhgggggggggggsss 
   ssssssssssssssssssssssssssssssssssssss 
         sssssssssssssssssssssssssssssss  
                        sss     ss
`,
			max_ammo = 1,
		},
		LevelMeta {
			template = `
           gggggggg          ggg             
     sssgggssssssssggggggggggsssggggggggss   
   sssssssssssssssssssssssssssssssssssssss 
   sssss    sssss             sss    sssss 
  ssss      ss  s             ss     sssss 
   ss        s                         ss  
   ss                                  ss  
   ss                      sss         ss  
   ss                     ssss         ss  
   ss                      ss          ss  
   ss                                  ss  
   ss                           9      ss  
   ss                         ssss     ss  
   ss                          ss      sss 
  sss                gg    s           ssss
sssss                ss    ss          ssss
 ssss         gg     ss    ss          sss
  sss         ss     ss    ss          ss  
   ss  0      ss     ss    ss          ss  
  sssgggggggggggggggggghhhhggggggggggggsss 
   sssssssssssssssssssssssssssssssssssssss 
         ssssssssssssssssssssssssssssssss  
                        sss     ss         
`,
			max_ammo = 2,
		},
		LevelMeta {
			template = `
           gggggggg          ggg           
     sssgggssssssssggggggggggsssggggggggss 
   sssssssssssssssssssssssssssssssssssssss 
   sssss    ssss              sss    sssss 
  ssss      ss                ss     sssss 
   ss        s                         ss  
   ss                                  ss  
   ss       9                          ss  
   ss     sssss                        ss  
   ss      ss                          ss  
  sss                                  ss  
  sss                                  ss  
  sss                      gppppggs    sss 
   ss                           ss     sss 
   ss       pppp                       sss 
   ss                                  ss  
   ss          ssgg                    ss  
   ss           ss                     ss  
   ss                                  ss  
   ss                                  sss 
  sss                                  ssss
sssss                   ggggg          ssss
 ssss                    sss           sss 
  sss                                  ss  
   ss             0                    ss  
  sssggggggggggggggggggggggggggggggggggsss 
   sssssssssssssssssssssssssssssssssssssss 
         ssssssssssssssssssssssssssssssss  
                        sss     ss         
`,
			max_ammo = 4,
		},
		LevelMeta {
			template = `
           gggggggg                                ggg   
     ssggssssssssgggggggggggggggggggggggggsssggggggggss 
   sssssssssssssssssssssssssssssssssssssssssssssssssssss 
   ssss   sssss                             sss    sssss 
  ssss    ss  s                             ss     sssss 
   ss      s                                         ss  
   ss      s                                         ss  
   ss                                                ss  
   ss                                                ss  
   ss                                                ss  
   ss                        pppppp                  ss  
   ss                                                ss  
   ss                                        9       ss  
   ss      pppppsss                        ssss      ss
   ss           ss                          ss       ss
  sss                                                ss
  sss                                                sss 
  sss                                                ssss
sssss                 sppppp                         ssss
 ssss                                                sss 
  sss             ppp                                ss  
   ss     0                                          ss  
  sssggggggggggggggggggggggggghhhhhhhhhhhhhhhhhhhhhhhsss
   ssssssssssssssssssssssssssssssssssssssssssssssssss
         sssssssssssssss       sssssssssssssssssss 
`,
			max_ammo = 2,
		},
		LevelMeta {
			template = `
           gggggggg                    ggg   
     ssggssssssssgggggggggggggsssggggggggss  
   sssssssssssssssssssssssssssssssssssssssss 
   ssss   sssss                 sss    sssss 
  ssss    ss  s                 ss     sssss 
   ss      s                             ss  
   ss                                    ss  
   ss                                    ss  
   sss                                 ssss  
   ssss                             sssssss  
  sssssssssg                9 gssssssssssss  
  ssssssssssgggggggg    ggggggsssssssssssss  
  sssss sssssssssssg    gsssssssssssssssssss 
  sss           ssssrrrrsssss      ssssssssss
   ss              s    ss           ssssssss
   ss                   s             ssssss 
sssss rrrrr             s             sssssss
 ssss r   r                            ssssss
  sss r   r                              sss 
   ss r 0 r                              ss  
  sssggggggggggggggggggggggggggggggggggggsss 
   sssssssssssssssssssssssssssssssssssssss   
         ssssssssssssssssssssssssssss  sss   
`,
			max_ammo = 2,
		},
		LevelMeta {
			template = `
           gggggggg                    ggg   
     ssggssssssssgggggggggggggsssggggggggss  
   sssssssssssssssssssssssssssssssssssssssss 
   ssss   sssss                 sss    sssss 
  ssss    ss  s                 ss     sssss 
   ss      s                             ss  
   ss                                    ss  
   ss                                    ss  
   ss                                    ss  
   ss                                    ss  
   ss                                    ss  
  sss                                    ss  
  sss                                    sss 
  sss                                    ssss
sssss                                    ssss
 ssss                                    sss 
  sss                                    ss  
   ss   0                          9     ss  
  sssggggggggg  rrrrrrr        ppsssshhhhsss 
   sssssssssss                   sssssssss   
         ssssshhhhhhhhhhhhhhhhhhhsssssssss   
              hhhhhhhhhhhhhhhhhhh            
`,
			max_ammo = 2,
		},
		LevelMeta {
			template = `
           gggggggg                    ggg   
     ssggssssssssgggggggggggggsssggggggggss  
   sssssssssssssssssssssssssssssssssssssssss 
   ssss   sssss                 sss    sssss 
  ssss                                  ssss 
   ss                              s     ss  
   ss          9                   s     ss  
   ss        sssss     sssssss     s     ss  
   sss        sss       sssss      s    sss  
   ssss                            s    sss  
  sssss                            s    sss  
  sssss                            s    sss  
  sssss                                 ssss 
  sss                                   sssss
   ss                                   sssss
   ss             ggggg   ppppgppp      ssss 
sssss             sssss                 sssss
 ssss              ss                   sssss
  sss                                    sss 
   ss     0                              ss  
  sssggggggggggggggggggggggggggggggggggggsss 
   sssssssssssssssssssssssssssssssssssssss   
         ssssssssssssssssssssssssssss  sss   
`,
			max_ammo = 3,
		},
		LevelMeta {
			template = `
                                  9                              
                             ssssssss   s                        
                               ssssss   s                        
                                  sss   s                        
                                   ss   s                        
                                   ss   s                        
                                   ss   s                        
h                                  ss   s                        
h                                   s   s                        
h                                   s   s                        
h                                                                
 h                                                               
 h                                                               
 h                                  ggggg                        
 hh                      rrrrr       sss                         
  h                                                              
  hh                                                            h
   h                                                           hh
   hh            0                                             h 
    h         ggggggg                                         hh 
     h         sssss                                         h   
      hh         s                                         hh    
        hhh                                              hhh     
           hhh                                         hh        
              hhhh                                 hhhh          
                  hhhhhh                       hhhh              
                        hhhhhhhhhhhhhhhhhhhhhhh                  
`,
			max_ammo = 5,
		},
		LevelMeta {
			template = `
  s                                                                     
  s                                                                     
  s  ssssssss                                                           
  s                                                                     
  s                      rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr               
  s                      hhhhhhhhhhhhhhhhhhhhhhhhhhhhhhhh               
  s                                                                     
                                                                        
                                                              pppppppppp
                                                                        
     sssss         sssss                                                
                              sssssssssss   sssssssss                   
                                        s   s                           
                                        s   s                           
         hhh hhh h  h     p p           s   s                           
         h    h  hh h     r r           s   s                           
         hh   h  h hh   r     r         s   s                           
         h   hhh h  h    rrrrr          s   s                 r         
                                        s   s                rr         
                                        s   s               rr          
                                                                        
       ggggggggggggg                                                    
gggggggggggggggggggggggggg     0         ggggggggggg                    
ggggggggggggggggggggggggggggggggggggggggggggggggggggg                   
  sgggggggggggggggggggggggggggggggggggggggggggggggggg                   
  ssssssssggggggggggggggggggggggggggggggggggggggggg                     
   ssssssssssssssssssssssggggggggggggggggggggssssss                     
       ssssssssssssssssssssssssssssssssssssssssssss                     
          sssssssssssssssssssssssssssssssssssssss                       
               sssssssssssssssssssssssssss                              
                    ssssssssssssssss                                    
`,
			max_ammo = 100,
		},
	}
	gs.level_templates = level_templates

	when ODIN_DEBUG {
		gs.level_index = 10
	}

	load_level(gs.level_index)

	// Init camera
	cam := rl.Camera2D{}
	cam.zoom = 1
	cam.offset = {(WORLD_PIXEL_WIDTH - PLAYER_WIDTH) / 2, WORLD_PIXEL_HEIGHT / 2}
	gs.camera = cam

	// Init rockets!
	rockets := [MAX_ROCKETS]Rocket{}
	for &r in rockets {
		r.pos = ROCKET_OFFSCREEN_LOC
	}
	gs.rockets = rockets

	explosions := [MAX_ROCKETS]Explosion{}
	for &e in explosions {
		e.pos = ROCKET_OFFSCREEN_LOC
		e.anim = Animation {
			frame_duration = 0.04,
			total_frames   = 14,
			frame_width    = 32,
			frame_height   = 32,
			sprite_key     = "explosion.png",
		}
		e.ended = false
	}
	gs.explosions = explosions

	render_target: rl.RenderTexture2D = rl.LoadRenderTexture(WORLD_PIXEL_WIDTH, WORLD_PIXEL_HEIGHT)
	defer rl.UnloadRenderTexture(render_target)
	for !rl.WindowShouldClose() {
		dt := rl.GetFrameTime()
		rl.UpdateMusicStream(music)
		update(dt)

		rl.BeginTextureMode(render_target)
		{
			rl.BeginMode2D(gs.camera)
			{
				rl.ClearBackground(rl.RAYWHITE)
				draw(dt)
			}
			rl.EndMode2D()
			draw_ui(dt)
		}
		rl.EndTextureMode()

		rl.BeginDrawing()
		{
			rl.DrawTexturePro(
				render_target.texture,
				rl.Rectangle {
					0,
					0,
					cast(f32)render_target.texture.width,
					-cast(f32)render_target.texture.height,
				},
				rl.Rectangle{0, 0, cast(f32)WINDOW_WIDTH, cast(f32)WINDOW_HEIGHT},
				rl.Vector2{},
				0.0,
				rl.RAYWHITE,
			)
			rl.DrawFPS(16, 16)
		}
		rl.EndDrawing()
	}
}
