class_name HandGesture
extends RefCounted
## Hand gestures from the 21 tracked points (MediaPipe order): how curled
## each finger is, whether the hand is a fist (grasp) and the pinch gap.
## Ported from Oswin's oswin-development branch; works on the HandTracker's
## points, which are scaled so the palm (wrist to middle knuckle) is 1 long.

# Starting landmark index for each finger.
const FINGERS = {
	"thumb": 1,
	"index": 5,
	"middle": 9,
	"ring": 13,
	"pinky": 17
}
# Minimum curl required for each finger to recognize a grasp.
const GRASP_THRESHOLDS = {
	"thumb": 0.20,
	"index": 0.45,
	"middle": 0.45,
	"ring": 0.45,
	"pinky": 0.45
}

# Calculate how much a joint is bending using three landmarks.
static func joint_bend(a: Vector3, b: Vector3, c: Vector3) -> float:
	# Calculate the direction of each finger segment.
	var first := b - a
	var second := c - b

	# Reject invalid segments with almost no length.
	if first.length_squared() < 0.000001:
		return -1.0

	if second.length_squared() < 0.000001:
		return -1.0

	# Calculate the angle between the segments in degrees.
	return rad_to_deg(first.angle_to(second))
	
static func calculate_curls(points: PackedVector3Array) -> Dictionary:
	var curls := {}

	# Make sure we have all 21 hand landmarks.
	if points.size() != 21:
		return curls

	# Calculate the curl of each finger.
	for finger in FINGERS:
		var i: int = FINGERS[finger]

		# Measure the bending of the first joint.
		var bend1 := joint_bend(
			points[i],
			points[i + 1],
			points[i + 2]
		)

		# Measure the bending of the second joint.
		var bend2 := joint_bend(
			points[i + 1],
			points[i + 2],
			points[i + 3]
		)

		# Reject invalid measurements.
		if bend1 < 0.0 or bend2 < 0.0:
			return {}

		# Combine both angles.
		var total_bend := bend1 + bend2

		# Normalize the curl to a value between 0 and 1.
		curls[finger] = clampf(total_bend / 180.0, 0.0, 1.0)

	return curls

## Thumb tip to index tip in palm lengths (wrist to middle knuckle), so it
## does not change with the hand's distance from the camera. About 0.1-0.25
## when pinching, 0.6-1.1 with the hand open.
static func pinch_distance(points: PackedVector3Array) -> float:
	if points.size() != 21:
		return INF
	var palm := points[0].distance_to(points[9])
	if palm < 0.000001:
		return INF
	return points[4].distance_to(points[8]) / palm


static func detect_grasp(curls: Dictionary) -> bool:

	# Check whether every finger meets its required threshold.
	for finger in GRASP_THRESHOLDS:

		# Make sure the finger has a valid curl measurement.
		if not curls.has(finger):
			return false

		# Reject the grasp if any finger isn't curled enough.
		if curls[finger] < GRASP_THRESHOLDS[finger]:
			return false

	# All five fingers meet their thresholds.
	return true
