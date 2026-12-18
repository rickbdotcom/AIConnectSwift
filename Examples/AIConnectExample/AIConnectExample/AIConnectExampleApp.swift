import SwiftUI

@main
struct AIConnectExampleApp: App {
  /// Shared with the CarPlay scene, which reaches it through `PlacesModel.shared`.
  private let places = PlacesModel.shared

  var body: some Scene {
    WindowGroup {
      ContentView(places: places, assistant: places.assistant, approvals: places.assistant.approvals)
    }
  }
}
