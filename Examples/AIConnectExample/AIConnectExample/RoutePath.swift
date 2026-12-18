import MapKit

/// A route's line, measured: where a point lies along it, and how far off it.
struct RoutePath {
  private let points: [MKMapPoint]
  /// Meters from the start to each point.
  private let distances: [CLLocationDistance]

  init(_ polyline: MKPolyline) {
    points = Array(UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount))
    var distances: [CLLocationDistance] = [0]
    for index in points.indices.dropFirst() {
      distances.append(distances[index - 1] + points[index - 1].distance(to: points[index]))
    }
    self.distances = distances
  }

  var length: CLLocationDistance { distances.last ?? 0 }

  /// The point `distance` meters from the start.
  func coordinate(at distance: CLLocationDistance) -> CLLocationCoordinate2D {
    guard let first = points.first else { return kCLLocationCoordinate2DInvalid }
    guard let end = distances.firstIndex(where: { $0 >= distance }), end > 0 else { return first.coordinate }
    let start = end - 1
    let segment = distances[end] - distances[start]
    let t = segment > 0 ? (distance - distances[start]) / segment : 0
    let a = points[start], b = points[end]
    return MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t).coordinate
  }

  /// How far along the route the closest point to `coordinate` is, and how far `coordinate` is from it.
  func locate(_ coordinate: CLLocationCoordinate2D) -> (along: CLLocationDistance, off: CLLocationDistance) {
    let point = MKMapPoint(coordinate)
    guard points.count > 1 else { return (0, points.first.map { $0.distance(to: point) } ?? .infinity) }
    var best = (along: 0.0, off: CLLocationDistance.infinity)
    for end in points.indices.dropFirst() {
      // Projects the point on each segment. Map points are flat, so this is plain vector math.
      let a = points[end - 1], b = points[end]
      let dx = b.x - a.x, dy = b.y - a.y
      let lengthSquared = dx * dx + dy * dy
      let t = lengthSquared > 0 ? max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
      let closest = MKMapPoint(x: a.x + dx * t, y: a.y + dy * t)
      let off = closest.distance(to: point)
      if off < best.off {
        best = (distances[end - 1] + (distances[end] - distances[end - 1]) * t, off)
      }
    }
    return best
  }
}
