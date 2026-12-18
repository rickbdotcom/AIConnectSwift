import MapKit
import SwiftUI

/// The page of one place. Opening it reads the place aloud.
struct PlaceDetailView: View {
  let places: PlacesModel
  let place: Place
  @State private var lookAround: MKLookAroundScene?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        preview
          .frame(height: 200)
          .clipShape(RoundedRectangle(cornerRadius: 12))

        VStack(alignment: .leading, spacing: 4) {
          Text(place.name).font(.title2.bold())
          Text(place.detailText).foregroundStyle(.secondary)
          if let town = place.town {
            Text(town).font(.subheadline)
          }
        }

        GroupBox {
          VStack(alignment: .leading, spacing: 8) {
            if let text = places.narrations[place.id], !text.isEmpty {
              Text(text).textSelection(.enabled)
            } else {
              if let summary = place.summary {
                Text(summary)
              }
              HStack {
                ProgressView()
                Text(.placeWriting).foregroundStyle(.secondary)
              }
            }
            if let note = places.notes[place.id] {
              Label(note, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          Label(.placeAbout, systemImage: "sparkles")
        }

        actions
      }
      .padding()
    }
    .navigationTitle(place.name)
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { places.narrate(place) }
    // Another place opened meanwhile keeps its own narration.
    .onDisappear { places.stopNarrating(place.id) }
    .task { lookAround = try? await MKLookAroundSceneRequest(mapItem: place.mapItem).scene }
  }

  @ViewBuilder private var preview: some View {
    if let lookAround {
      LookAroundPreview(initialScene: lookAround)
    } else {
      Map(initialPosition: .camera(MapCamera(centerCoordinate: place.coordinate, distance: 1_000))) {
        Marker(place.name, systemImage: place.symbol, coordinate: place.coordinate)
      }
      .allowsHitTesting(false)
    }
  }

  private var actions: some View {
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        if places.narrator.speakingID == place.id {
          Button { places.stopNarrating() } label: {
            Label(.commonStop, systemImage: "stop.fill").frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
        } else {
          Button { places.narrate(place) } label: {
            Label(.placeListen, systemImage: "speaker.wave.2.fill").frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
        }
        Button { Task { await places.planRoute(to: place.mapItem) } } label: {
          Label(.placeRouteHere, systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .disabled(places.isRouting)
      }

      Button {
        place.mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
      } label: {
        Label(.placeDirectionsInMaps, systemImage: "car.fill").frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
    }
    .controlSize(.large)
  }
}
