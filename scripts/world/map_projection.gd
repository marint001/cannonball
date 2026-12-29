class_name MapProjection
## Latitude and longitude to map metres and back. Must match Projection in tools/build_roads.py.

const F := 1.0 / 298.257223563
const N := F / (2.0 - F)

var _lat0: float
var _lon0: float
var _north0 := 0.0


func _init(lat0: float, lon0: float) -> void:
	_lat0 = lat0
	_lon0 = deg_to_rad(lon0)
	_north0 = _project(lat0, lon0)[1]


func to_map(lat: float, lon: float) -> Vector3:
	var p := _project(lat, lon)
	return Vector3(p[0], 0.0, p[1])


## [latitude, longitude] of a map position.
func to_lat_lon(x: float, z: float) -> Array[float]:
	var lat := _lat0 - z / 110600.0
	var lon := rad_to_deg(_lon0) + x / (111320.0 * cos(deg_to_rad(lat)))
	for i in 8:  # each round removes almost all of the error that is left
		var p := _project(lat, lon)
		lat -= (z - p[1]) / 110600.0
		lon += (x - p[0]) / (111320.0 * cos(deg_to_rad(lat)))
	return [lat, lon]


## Map metres as [x, z] in full precision, which Vector3 does not have.
func _project(lat: float, lon: float) -> Array[float]:
	var e := sqrt(F * (2.0 - F))
	var big := 6378137.0 / (1.0 + N) * (1.0 + N * N / 4.0 + pow(N, 4) / 64.0)
	var alpha := [N / 2.0 - 2.0 * N * N / 3.0 + 5.0 * pow(N, 3) / 16.0,
			13.0 * N * N / 48.0 - 3.0 * pow(N, 3) / 5.0, 61.0 * pow(N, 3) / 240.0]
	var s := sin(deg_to_rad(lat))
	var dlon := deg_to_rad(lon) - _lon0
	var t := sinh(atanh(s) - e * atanh(e * s))
	var xi := atan2(t, cos(dlon))
	var eta := atanh(sin(dlon) / sqrt(1.0 + t * t))
	var x := eta
	var y := xi
	for j in 3:
		var m := 2.0 * (j + 1)
		x += alpha[j] * cos(m * xi) * sinh(m * eta)
		y += alpha[j] * sin(m * xi) * cosh(m * eta)
	return [big * x, -big * y - _north0]
