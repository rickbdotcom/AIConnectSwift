import MapKit

/// An interesting place, as the user's AI described it.
struct Place: Identifiable, Hashable {
  /// Built from the name and position, so the same place found again keeps its narration.
  let id: String
  let name: String
  let categoryName: String
  /// What the AI said about the place when suggesting it, in one sentence.
  let summary: String?
  /// The town or area the AI placed it in.
  let town: String?
  /// Where the AI says the place is, which may be approximate.
  let coordinate: CLLocationCoordinate2D
  /// For directions to the place.
  let mapItem: MKMapItem
  /// Meters from the user, or from the middle of the searched area when the user's location is unknown.
  /// For a place along the route, meters along the route from its start.
  private(set) var distance: CLLocationDistance = 0
  private(set) var isAlongRoute = false

  init(name: String, category: String?, coordinate: CLLocationCoordinate2D, summary: String?, town: String?) {
    id = "\(name)|\(String(format: "%.3f,%.3f", coordinate.latitude, coordinate.longitude))"
    self.name = name
    categoryName = category.map { $0.prefix(1).localizedUppercase + $0.dropFirst() }
      ?? String(localized: .placeDefaultCategory)
    self.summary = summary
    self.town = town
    self.coordinate = coordinate
    let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
    item.name = name
    mapItem = item
  }

  mutating func measure(from origin: CLLocation) {
    distance = origin.distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
    isAlongRoute = false
  }

  /// Measures the place along `path`, and returns how far off the route it is.
  @discardableResult
  mutating func measure(along path: RoutePath) -> CLLocationDistance {
    let (along, off) = path.locate(coordinate)
    distance = along
    isAlongRoute = true
    return off
  }

  static func == (lhs: Place, rhs: Place) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }

  /// "2 km away", or "12 km along the route".
  var distanceText: LocalizedStringResource {
    let measured = Measurement(value: distance, unit: UnitLength.meters)
      .formatted(.measurement(width: .abbreviated, usage: .road))
    return isAlongRoute ? .placeDistanceAlongRoute(distance: measured) : .placeDistanceAway(distance: measured)
  }

  /// "Museum · 2 km away"
  var detailText: LocalizedStringResource {
    .placeDetail(category: categoryName, distance: String(localized: distanceText))
  }

  /// What the app can say about the place when the AI can't tell more, followed by the AI's summary.
  var basicDescription: String {
    let category = categoryName.localizedLowercase
    let distance = String(localized: distanceText)
    let description = town.map {
      String(localized: .placeBasicDescriptionInTown(category: category, distance: distance, town: $0))
    } ?? String(localized: .placeBasicDescription(category: category, distance: distance))
    return summary.map { String(localized: .placeDescriptionWithSummary(description: description, summary: $0)) }
      ?? description
  }

  /// A symbol for the category, matched on words since the AI names categories freely.
  var symbol: String {
    let category = categoryName.lowercased()
    let symbols: [(words: [String], symbol: String)] = [
      (["museum", "gallery"], "building.columns.fill"),
      (["zoo", "wildlife"], "pawprint.fill"),
      (["aquarium"], "fish.fill"),
      (["beach", "coast"], "beach.umbrella.fill"),
      (["lake", "river", "waterfall", "falls", "spring"], "water.waves"),
      (["mountain", "peak", "viewpoint", "lookout", "view", "canyon"], "mountain.2.fill"),
      (["park", "garden", "forest", "nature", "trail", "reserve"], "tree.fill"),
      (["theater", "theatre", "music", "concert", "cinema"], "theatermasks.fill"),
      (["church", "cathedral", "temple", "mosque", "synagogue", "monastery", "mission"], "building.fill"),
      (["castle", "fort", "palace"], "crown.fill"),
      (["historic", "monument", "memorial", "landmark", "ruin"], "building.columns"),
      (["bridge"], "road.lanes"),
      (["stadium", "sport"], "sportscourt.fill"),
      (["library"], "books.vertical.fill"),
      (["university", "college"], "graduationcap.fill"),
      (["winery", "vineyard"], "wineglass.fill"),
      (["brewery"], "mug.fill"),
      (["amusement", "theme park"], "ferriswheel"),
      (["marina", "harbor", "harbour", "pier"], "sailboat.fill"),
      (["camp"], "tent.fill"),
    ]
    return symbols.first { $0.words.contains(where: category.contains) }?.symbol ?? "star.fill"
  }
}

extension MKCoordinateRegion {
  /// The distance from the middle of the region to a corner.
  var radius: CLLocationDistance {
    let middle = CLLocation(latitude: center.latitude, longitude: center.longitude)
    let corner = CLLocation(latitude: min(center.latitude + span.latitudeDelta / 2, 90),
                            longitude: center.longitude + span.longitudeDelta / 2)
    return middle.distance(from: corner)
  }

  /// Whether `coordinate` is inside the region, grown by `margin` (0.1 is 10%) on each side.
  func contains(_ coordinate: CLLocationCoordinate2D, margin: Double = 0) -> Bool {
    abs(coordinate.latitude - center.latitude) <= span.latitudeDelta * (0.5 + margin)
      && abs(coordinate.longitude - center.longitude) <= span.longitudeDelta * (0.5 + margin)
  }
}
