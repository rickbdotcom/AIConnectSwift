import AIConnect
import MapKit
import SwiftUI

struct ContentView: View {
  let places: PlacesModel
  @ObservedObject var assistant: Assistant
  @ObservedObject var approvals: ToolApprovals

  @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
  @State private var visibleRegion: MKCoordinateRegion?
  @State private var selection: Place.ID?
  @State private var showingList = false
  @State private var showingDestinations = false
  /// The places pushed in the sheet: one when a place is open.
  @State private var path: [Place] = []

  var body: some View {
    NavigationStack { mapScreen }
    .modifier(MapAlerts(places: places, assistant: assistant, approvals: approvals))
    .onAppear { places.requestLocation() }
    // Tapping a marker opens its page.
    .onChange(of: selection) { _, id in
      guard let id, let place = places.places.first(where: { $0.id == id }) else { return }
      path = [place]
      showingList = true
    }
    .onChange(of: path) { _, path in
      if path.isEmpty { selection = nil }
    }
    // Shows the whole of a new route, and the user again when it ends.
    .onChange(of: places.route.map(ObjectIdentifier.init)) {
      if let route = places.route {
        let rect = route.polyline.boundingMapRect
        withAnimation { position = .rect(rect.insetBy(dx: -rect.width * 0.15, dy: -rect.height * 0.15)) }
      } else {
        withAnimation { position = .userLocation(fallback: .automatic) }
      }
    }
  }

  /// The map with its route, places and buttons, and the sheets it opens.
  private var mapScreen: some View {
    Map(position: $position, selection: $selection) {
      UserAnnotation()
      if let route = places.route {
        MapPolyline(route.polyline)
          .stroke(.blue, lineWidth: 6)
      }
      if let destination = places.destination {
        Marker(title(of: destination), systemImage: "flag.checkered", coordinate: destination.placemark.coordinate)
          .tint(.blue)
      }
      ForEach(places.places) { place in
        Marker(place.name, systemImage: place.symbol, coordinate: place.coordinate)
          .tint(places.narrator.speakingID == place.id ? .orange : .red)
          .tag(place.id)
      }
    }
    .mapControls {
      MapUserLocationButton()
      MapCompass()
      MapScaleView()
    }
    .onMapCameraChange(frequency: .onEnd) { visibleRegion = $0.region }
    .safeAreaInset(edge: .top) {
      if let summary = places.routeSummary {
        RouteBanner(summary: summary) { places.endRoute() }
      }
    }
    .safeAreaInset(edge: .bottom) { searchButtons }
    .navigationTitle(Text(.mapTitle))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !places.places.isEmpty {
        ToolbarItem(placement: .topBarLeading) {
          Button { showingList = true } label: {
            Label(.mapShowPlaces, systemImage: "list.bullet")
          }
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button { showingDestinations = true } label: {
          Label(.mapPlanRoute, systemImage: "arrow.triangle.turn.up.right.diamond")
        }
        .disabled(places.isRouting)
      }
      ToolbarItem(placement: .topBarTrailing) {
        AccountMenu(assistant: assistant, client: assistant.client)
      }
    }
    .sheet(isPresented: $showingList, onDismiss: { path = [] }) {
      PlacesSheet(places: places, path: $path,
                  searchAgain: places.isAlongRoute ? searchAlongRoute : search)
    }
    .sheet(isPresented: $showingDestinations) {
      DestinationSearchView(places: places, near: visibleRegion)
    }
  }

  /// The search buttons under the map: along the route and here while a route is on, the map area otherwise.
  private var searchButtons: some View {
    HStack {
      if places.route != nil {
        Button(action: searchAlongRoute) {
          Label(.mapAlongRoute, systemImage: "point.topright.arrow.triangle.backward.to.point.bottomleft.scurvepath")
        }
        .buttonStyle(.borderedProminent)
        Button(action: search) {
          Label(.mapHere, systemImage: "sparkle.magnifyingglass")
        }
        .buttonStyle(.bordered)
        .background(.regularMaterial, in: Capsule())
      } else {
        Button(action: search) {
          Label(findTitle, systemImage: "sparkle.magnifyingglass")
            .padding(.horizontal, 8)
        }
        .buttonStyle(.borderedProminent)
      }
    }
    .controlSize(.large)
    .disabled(places.isSearching)
    .padding(.bottom, 8)
  }

  private func title(of destination: MKMapItem) -> String {
    destination.name ?? String(localized: LocalizedStringResource.mapDestination)
  }

  private var findTitle: LocalizedStringResource {
    showsUser ? .mapFindNearMe : .mapFindOnMap
  }

  /// Whether the user's location is in the map area the search covers.
  /// Before the map reports its area, it is centering on the user.
  private var showsUser: Bool {
    guard let here = places.currentLocation else { return false }
    return visibleRegion?.contains(here.coordinate) ?? true
  }

  private func search() {
    path = []
    showingList = true
    Task { await places.findPlaces(in: visibleRegion) }
  }

  private func searchAlongRoute() {
    path = []
    showingList = true
    Task { await places.findPlacesAlongRoute() }
  }
}

/// The alerts over the map: a route that failed, a sign in that failed, and a tool the AI asks to run.
struct MapAlerts: ViewModifier {
  let places: PlacesModel
  @ObservedObject var assistant: Assistant
  @ObservedObject var approvals: ToolApprovals

  func body(content: Content) -> some View {
    content
      .alert(Text(LocalizedStringResource.routeFailedTitle), isPresented: routeFailed) {
        Button(LocalizedStringResource.commonOk) {}
      } message: {
        if let error = places.routeError { Text(error) }
      }
      .alert(Text(LocalizedStringResource.signInFailedTitle), isPresented: signInFailed) {
        Button(LocalizedStringResource.commonOk) {}
      } message: {
        if let error = assistant.signInError { Text(error) }
      }
      .alert(item: $approvals.pending) { request in
        Alert(
          title: Text(LocalizedStringResource.toolAllowTitle(tool: request.tool)),
          message: Text(verbatim: request.arguments),
          primaryButton: .default(Text(LocalizedStringResource.toolAllow)) { approvals.answer(true) },
          secondaryButton: .cancel(Text(LocalizedStringResource.toolRefuse)) { approvals.answer(false) }
        )
      }
  }

  private var routeFailed: Binding<Bool> {
    Binding(get: { places.routeError != nil }, set: { if !$0 { places.routeError = nil } })
  }

  private var signInFailed: Binding<Bool> {
    Binding(get: { assistant.signInError != nil }, set: { if !$0 { assistant.signInError = nil } })
  }
}

struct RouteBanner: View {
  let summary: LocalizedStringResource
  let end: () -> Void

  var body: some View {
    HStack {
      Image(systemName: "car.fill").foregroundStyle(.blue)
      Text(summary).font(.subheadline.weight(.medium)).lineLimit(1)
      Spacer()
      Button(.routeEnd, role: .destructive, action: end)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
    .padding(12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    .padding(.horizontal)
  }
}

/// Picks where to go, then plans the route there.
struct DestinationSearchView: View {
  let places: PlacesModel
  let near: MKCoordinateRegion?
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var results: [MKMapItem] = []

  var body: some View {
    NavigationStack {
      List(results, id: \.self) { item in
        Button {
          Task { await places.planRoute(to: item) }
          dismiss()
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Group {
              if let name = item.name {
                Text(name)
              } else {
                Text(.destinationUnnamed)
              }
            }
            .foregroundStyle(.primary)
            if let address = item.placemark.title {
              Text(address).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      .listStyle(.plain)
      .overlay {
        if results.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
          ContentUnavailableView.search(text: query)
        }
      }
      .navigationTitle(Text(.destinationTitle))
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                  prompt: Text(.destinationSearchPrompt))
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(.commonCancel) { dismiss() }
        }
      }
      // Searches once typing pauses, so each keystroke doesn't cost a MapKit request.
      .task(id: query) {
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        results = await places.searchDestinations(query, near: near)
      }
    }
  }
}

struct PlacesSheet: View {
  let places: PlacesModel
  @Binding var path: [Place]
  let searchAgain: () -> Void

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if places.isSearching {
          ProgressView { Text(.placesAsking) }
        } else if let error = places.searchError {
          ContentUnavailableView {
            Label(.placesNothingFound, systemImage: "mappin.slash")
          } description: {
            Text(error)
          }
        } else {
          List {
            ForEach(places.places) { place in
              NavigationLink(value: place) {
                PlaceRow(place: place, isSpeaking: places.narrator.speakingID == place.id)
              }
            }
          }
          .listStyle(.plain)
        }
      }
      .navigationTitle(Text(places.isAlongRoute ? .placesTitleAlongRoute : .placesTitleNearby))
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: Place.self) { place in
        PlaceDetailView(places: places, place: place)
      }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(action: searchAgain) {
            Label(.placesSearchAgain, systemImage: "arrow.clockwise")
          }
          .disabled(places.isSearching)
        }
      }
    }
    .presentationDetents([.medium, .large])
    // The map stays usable behind the sheet, to move it before searching again.
    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
  }
}

struct PlaceRow: View {
  let place: Place
  let isSpeaking: Bool

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: place.symbol)
        .foregroundStyle(.white)
        .frame(width: 36, height: 36)
        .background(isSpeaking ? Color.orange : Color.red, in: Circle())
      VStack(alignment: .leading, spacing: 2) {
        Text(place.name).font(.headline)
        Text(place.detailText)
          .font(.subheadline)
          .foregroundStyle(.secondary)
        if let summary = place.summary {
          Text(summary)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
      }
      Spacer()
      if isSpeaking {
        Image(systemName: "speaker.wave.2.fill")
          .foregroundStyle(.orange)
          .accessibilityLabel(Text(.placeSpeaking))
      }
    }
  }
}

struct AccountMenu: View {
  @ObservedObject var assistant: Assistant
  @ObservedObject var client: AIConnect

  var body: some View {
    Menu {
      if client.isSignedIn {
        Text(.accountSignedIn(account: assistant.accountLine))
        Button(.accountSignOut, role: .destructive) { assistant.signOut() }
      } else {
        Text(.accountSignInPrompt)
        Button(.accountSignInOpenRouter) { assistant.signIn(with: Config.openRouter) }
        Button(.accountSignInTensorPass) {
          if let tensorPass = Config.tensorPass { assistant.signIn(with: tensorPass) }
        }
        .disabled(Config.tensorPass == nil)
      }
    } label: {
      Label(.accountMenu, systemImage: client.isSignedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
    }
  }
}

#Preview {
  let places = PlacesModel.shared
  return ContentView(places: places, assistant: places.assistant, approvals: places.assistant.approvals)
}
