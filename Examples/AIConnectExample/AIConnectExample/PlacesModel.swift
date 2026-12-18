import AIConnect
import MapKit
import Observation

/// Finds interesting places and narrates them. One instance serves the phone and CarPlay,
/// so a search made in the car shows on the phone too.
///
/// The user's AI, through AIConnect, picks the places and tells about them: the app takes its answers as they are,
/// positions included.
@MainActor
@Observable
final class PlacesModel {
  static let shared = PlacesModel()

  private(set) var places: [Place] = []
  private(set) var isSearching = false
  private(set) var searchError: LocalizedStringResource?
  /// What the model wrote about each place, filled in as it writes.
  private(set) var narrations: [Place.ID: String] = [:]
  /// Why a narration is only the basic one, such as not being signed in.
  private(set) var notes: [Place.ID: LocalizedStringResource] = [:]
  /// The place last asked to be narrated.
  private(set) var narratingID: Place.ID?

  /// The route being followed, from the user's location to `destination`.
  private(set) var route: MKRoute?
  private(set) var destination: MKMapItem?
  private(set) var isRouting = false
  var routeError: LocalizedStringResource?
  /// Whether `places` came from a search along the route rather than around an area.
  private(set) var isAlongRoute = false

  let narrator = Narrator()
  let assistant = Assistant()

  @ObservationIgnored private let locationManager = CLLocationManager()
  @ObservationIgnored private var narrating: Task<Void, Never>?
  /// Narrations the model wrote to the end, which can be read again without asking.
  @ObservationIgnored private var complete: Set<Place.ID> = []
  /// Counts searches, so an older search's answer is dropped when a newer one started or the places were cleared.
  @ObservationIgnored private var searchCount = 0

  func requestLocation() {
    if locationManager.authorizationStatus == .notDetermined { locationManager.requestWhenInUseAuthorization() }
  }

  /// The user's last known location.
  var currentLocation: CLLocation? { locationManager.location }

  // MARK: Searching

  /// Asks the AI for interesting places in the map area `region`,
  /// or within 5 km of the user when no map area is shown yet, or in the car.
  func findPlaces(in region: MKCoordinateRegion?) async {
    guard !isSearching else { return }
    let search = startSearch()
    defer { finishSearch(search) }

    let here = locationManager.location
    guard let center = region?.center ?? here?.coordinate else {
      searchError = .searchLocationUnknown
      return
    }
    let area = await areaName(at: center)
    let question: String
    if let region {
      // The map's edges, so the places fill what the user sees.
      question = """
        List up to 12 interesting places inside this map area\(area.map { " around \($0)" } ?? ""): \
        latitudes \(degrees(center.latitude - region.span.latitudeDelta / 2)) to \
        \(degrees(center.latitude + region.span.latitudeDelta / 2)), longitudes \
        \(degrees(center.longitude - region.span.longitudeDelta / 2)) to \
        \(degrees(center.longitude + region.span.longitudeDelta / 2)). \
        Spread them over the area, and leave out anything outside it.
        \(Self.answerFormat)
        """
    } else {
      question = """
        List up to 12 interesting places within about \(kilometers(5_000)) of latitude \
        \(degrees(center.latitude)), longitude \(degrees(center.longitude))\(area.map { ", in \($0)" } ?? "").
        \(Self.answerFormat)
        """
    }

    // Distances count from the user when they are in the searched area, from its middle otherwise.
    let middle = CLLocation(latitude: center.latitude, longitude: center.longitude)
    let userIsInside = here.map { region?.contains($0.coordinate) ?? true } ?? false
    let origin = userIsInside ? here ?? middle : middle

    guard let suggestions = await suggestions(for: question, search: search) else { return }
    isAlongRoute = false
    places = suggestions
      // The model's positions can be a little off, so places just past the edge stay.
      .filter { region?.contains($0.coordinate, margin: 0.1) ?? true }
      .map { var place = $0; place.measure(from: origin); return place }
      .sorted { $0.distance < $1.distance }
    if places.isEmpty { searchError = .searchNoneInArea }
  }

  /// Asks the AI for interesting places close to the route, and lists them in the order the route passes them.
  func findPlacesAlongRoute() async {
    guard let route, !isSearching else { return }
    let search = startSearch()
    defer { finishSearch(search) }

    let path = RoutePath(route.polyline)
    let corridor = min(max(path.length / 40, 2_000), 8_000)
    // The model reads places better than bare coordinates: name both ends, and give points along the way.
    let points = (0...8).map { path.coordinate(at: path.length * Double($0) / 8) }
    let from = await areaName(at: points[0])
    let destinationPlacemark = destination?.placemark
    let to = [destination?.name, destinationPlacemark?.locality, destinationPlacemark?.administrativeArea]
      .compactMap { $0 }.joined(separator: ", ")
    let question = """
      I'm driving \(kilometers(path.length))\(from.map { " from \($0)" } ?? "")\
      \(to.isEmpty ? "" : " to \(to)")\(route.name.isEmpty ? "" : ", via \(route.name)").
      The route passes these points in order: \
      \(points.map { "(\(degrees($0.latitude)), \(degrees($0.longitude)))" }.joined(separator: ", ")).
      List up to 15 interesting places within about \(kilometers(corridor)) of this route, \
      spread along the whole way, in the order I'll pass them.
      \(Self.answerFormat)
      """
    guard let suggestions = await suggestions(for: question, search: search), self.route === route else { return }
    isAlongRoute = true
    // The model's positions can be off, so it gets twice the room before a place counts as off the route.
    places = suggestions
      .compactMap { var place = $0; return place.measure(along: path) <= corridor * 2 ? place : nil }
      .sorted { $0.distance < $1.distance }
    if places.isEmpty { searchError = .searchNoneAlongRoute }
  }

  private static let answerFormat = """
    Answer with this JSON: {"places": [{"name": "...", "category": "museum, park, historic site, viewpoint...", \
    "town": "the town or area it is in", "latitude": 0.0, "longitude": 0.0, \
    "summary": "one sentence on why it is worth a stop"}]}
    """

  /// The places in the AI's answer to `question`; nil, with `searchError` saying why, when there is no answer
  /// or a newer search has started meanwhile.
  private func suggestions(for question: String, search: Int) async -> [Place]? {
    do {
      guard assistant.client.isSignedIn else { throw AIConnectError.notSignedIn }
      let answer = try await assistant.answer(question, system: Config.placesPrompt)
      guard search == searchCount else { return nil }
      return try answer.placeSuggestions().map(\.place)
    } catch AIConnectError.notSignedIn {
      searchError = .searchSignIn
    } catch {
      guard search == searchCount else { return nil }
      searchError = assistant.describe(error)
    }
    return nil
  }

  private func startSearch() -> Int {
    searchCount += 1
    isSearching = true
    searchError = nil
    return searchCount
  }

  private func finishSearch(_ search: Int) {
    if search == searchCount { isSearching = false }
  }

  /// "Palo Alto, California, United States", to tell the model where the coordinates are.
  private func areaName(at coordinate: CLLocationCoordinate2D) async -> String? {
    let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
    let parts = [placemark.locality, placemark.administrativeArea, placemark.country].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  private func kilometers(_ meters: CLLocationDistance) -> String {
    Measurement(value: meters, unit: UnitLength.meters).formatted(.measurement(width: .wide, usage: .road))
  }

  private func degrees(_ value: CLLocationDegrees) -> String { String(format: "%.4f", value) }

  // MARK: Routing

  /// Places and addresses matching `query`, for picking a destination.
  func searchDestinations(_ query: String, near region: MKCoordinateRegion?) async -> [MKMapItem] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return [] }
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = query
    request.resultTypes = [.pointOfInterest, .address]
    if let region {
      request.region = region
    } else if let here = locationManager.location {
      request.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
    }
    return (try? await MKLocalSearch(request: request).start().mapItems) ?? []
  }

  /// Plans a driving route from the user's location to `destination`.
  func planRoute(to destination: MKMapItem) async {
    isRouting = true
    defer { isRouting = false }
    routeError = nil
    let request = MKDirections.Request()
    request.source = .forCurrentLocation()
    request.destination = destination
    request.transportType = .automobile
    do {
      guard let route = try await MKDirections(request: request).calculate().routes.first else {
        routeError = destination.name.map { .routeNotFound(destination: $0) } ?? .routeNotFoundUnnamed
        return
      }
      // Places found along the old route are no longer along the way.
      if isAlongRoute { clearPlaces() }
      self.route = route
      self.destination = destination
    } catch {
      let reason = error.localizedDescription
      routeError = destination.name.map { .routeFailed(destination: $0, reason: reason) } ?? .routeFailedUnnamed(reason: reason)
    }
  }

  func endRoute() {
    route = nil
    destination = nil
    if isAlongRoute { clearPlaces() }
  }

  /// "Golden Gate Park · 25 min · 18 km"
  var routeSummary: LocalizedStringResource? {
    guard let route else { return nil }
    let time = Duration.seconds(route.expectedTravelTime)
      .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    let distance = Measurement(value: route.distance, unit: UnitLength.meters)
      .formatted(.measurement(width: .abbreviated, usage: .road))
    return destination?.name.map { .routeSummary(destination: $0, time: time, distance: distance) }
      ?? .routeSummaryUnnamed(time: time, distance: distance)
  }

  private func clearPlaces() {
    searchCount += 1
    places = []
    searchError = nil
    isSearching = false
    isAlongRoute = false
  }

  // MARK: Narrating

  /// Reads `place` aloud: its name right away, then what the model writes about it, sentence by sentence.
  func narrate(_ place: Place) {
    narrating?.cancel()
    narratingID = place.id
    narrator.begin(place.id)
    narrator.feed("\(place.name). ")

    if complete.contains(place.id), let text = narrations[place.id] {
      narrator.feed(text)
      narrator.finish()
      return
    }

    narrations[place.id] = nil
    notes[place.id] = nil
    narrating = Task {
      var text = ""
      do {
        guard assistant.client.isSignedIn else { throw AIConnectError.notSignedIn }
        for try await event in assistant.ask(question(about: place)) {
          guard case .text(let piece) = event, !Task.isCancelled else { continue }
          text += piece
          narrations[place.id] = text
          narrator.feed(piece)
        }
        // A narration cut off halfway is asked again next time.
        if Task.isCancelled {
          narrations[place.id] = nil
          return
        }
        complete.insert(place.id)
      } catch {
        guard !Task.isCancelled else { return }
        // When the AI can't answer, the app says what the AI told when suggesting the place.
        narrations[place.id] = place.basicDescription
        notes[place.id] = assistant.describe(error)
        narrator.feed(place.basicDescription)
      }
      narrator.finish()
    }
  }

  /// Stops narrating, only if the narration is still about `id` when one is given.
  func stopNarrating(_ id: Place.ID? = nil) {
    guard id == nil || id == narratingID else { return }
    narrating?.cancel()
    narrating = nil
    narrator.stop()
  }

  private func question(about place: Place) -> String {
    let position = "\(degrees(place.coordinate.latitude)), \(degrees(place.coordinate.longitude))"
    return """
      Tell me about \(place.name), a \(place.categoryName.lowercased())\
      \(place.town.map { " in \($0)" } ?? "") (coordinates \(position)).\
      \(place.summary.map { " You described it as: \($0)" } ?? "")
      In 3 to 5 sentences, say what makes it interesting: its history, what to see there, or a fun fact.
      If you don't know this exact place, say so briefly and describe what a visitor can expect.
      Don't start by repeating its name.
      """
  }
}

// MARK: Reading the model's answer

/// One place as the model describes it in its JSON answer.
private struct PlaceSuggestion: Decodable {
  let name: String
  let category: String?
  let town: String?
  let latitude: Double
  let longitude: Double
  let summary: String?

  var place: Place {
    Place(name: name, category: category, coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
          summary: summary, town: town)
  }
}

private struct PlaceSuggestions: Decodable {
  let places: [PlaceSuggestion]
}

enum PlacesError: LocalizedError {
  case unreadableAnswer

  var errorDescription: String? { String(localized: .errorUnreadableAnswer) }
}

extension String {
  /// The places in a model's answer: its JSON object, or a bare array, even with prose or code fences around it.
  fileprivate func placeSuggestions() throws -> [PlaceSuggestion] {
    let decoder = JSONDecoder()
    let valid: (PlaceSuggestion) -> Bool = {
      !$0.name.isEmpty && abs($0.latitude) <= 90 && abs($0.longitude) <= 180 && ($0.latitude, $0.longitude) != (0, 0)
    }
    if let start = firstIndex(of: "{"), let end = lastIndex(of: "}"), start < end,
       let answer = try? decoder.decode(PlaceSuggestions.self, from: Data(self[start...end].utf8)) {
      return answer.places.filter(valid)
    }
    if let start = firstIndex(of: "["), let end = lastIndex(of: "]"), start < end,
       let answer = try? decoder.decode([PlaceSuggestion].self, from: Data(self[start...end].utf8)) {
      return answer.filter(valid)
    }
    throw PlacesError.unreadableAnswer
  }
}
