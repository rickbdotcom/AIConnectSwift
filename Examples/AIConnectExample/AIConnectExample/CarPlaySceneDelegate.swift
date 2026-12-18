import CarPlay
import Observation
import UIKit

/// The CarPlay side, as a driving task app: driving task apps get list templates but no map of their own,
/// so the car lists places and reads them aloud, while routes are planned on the phone.
/// Listed in Info.plist's scene manifest.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  private let places = PlacesModel.shared
  private var interfaceController: CPInterfaceController?
  private let rootTemplate = CPListTemplate(title: String(localized: .carPlayTitle), sections: [])
  private var listTemplate: CPListTemplate?

  func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                didConnect interfaceController: CPInterfaceController) {
    self.interfaceController = interfaceController
    places.requestLocation()
    rootTemplate.trailingNavigationBarButtons = [stopButton()]
    updateRoot()
    interfaceController.setRootTemplate(rootTemplate, animated: false, completion: nil)
    observePlaces()
  }

  func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                didDisconnectInterfaceController interfaceController: CPInterfaceController) {
    self.interfaceController = nil
    listTemplate = nil
  }

  // MARK: Root

  /// Nearby always; Along your route and End route while the phone has a route on.
  private func updateRoot() {
    var items = [
      item(.carPlayNearby, detail: .carPlayNearbyDetail, symbol: "sparkle.magnifyingglass") { [weak self] in
        self?.showPlaces(alongRoute: false)
      },
    ]
    if let summary = places.routeSummary {
      items.append(item(.carPlayAlongYourRoute, detail: summary, symbol: "car.fill") { [weak self] in
        self?.showPlaces(alongRoute: true)
      })
      items.append(item(.carPlayEndRoute, detail: nil, symbol: "xmark.circle") { [weak self] in
        self?.places.endRoute()
      })
    } else {
      items.append(item(.carPlayAlongARoute, detail: .carPlayPlanOnIPhone, symbol: "car") {})
    }
    rootTemplate.updateSections([CPListSection(items: items)])
  }

  private func item(_ text: LocalizedStringResource, detail: LocalizedStringResource?, symbol: String,
                    action: @escaping @MainActor () -> Void) -> CPListItem {
    let item = CPListItem(text: String(localized: text), detailText: detail.map { String(localized: $0) },
                          image: UIImage(systemName: symbol))
    item.accessoryType = .disclosureIndicator
    item.handler = { _, completion in
      action()
      completion()
    }
    return item
  }

  private func stopButton() -> CPBarButton {
    CPBarButton(title: String(localized: .commonStop)) { [weak self] _ in self?.places.stopNarrating() }
  }

  // MARK: Places

  private func showPlaces(alongRoute: Bool) {
    let list = CPListTemplate(title: String(localized: alongRoute ? .carPlayAlongYourRoute : .carPlayNearby),
                              sections: [])
    list.emptyViewTitleVariants = [String(localized: .carPlayAsking)]
    list.trailingNavigationBarButtons = [stopButton()]
    listTemplate = list
    interfaceController?.pushTemplate(list, animated: true, completion: nil)
    Task {
      if alongRoute {
        await places.findPlacesAlongRoute()
      } else {
        // No map in the car, so the search is around the user.
        await places.findPlaces(in: nil)
      }
      if let error = places.searchError {
        list.emptyViewTitleVariants = [String(localized: .placesNothingFound)]
        list.emptyViewSubtitleVariants = [String(localized: error)]
      }
      updateList()
    }
  }

  private func updateList() {
    guard let list = listTemplate else { return }
    let items = places.places.prefix(CPListTemplate.maximumItemCount).map { place in
      let item = CPListItem(text: place.name, detailText: String(localized: place.detailText),
                            image: UIImage(systemName: place.symbol))
      item.isPlaying = places.narrator.speakingID == place.id
      item.playingIndicatorLocation = .trailing
      let id = place.id
      item.handler = { [weak self] _, completion in
        self?.select(id)
        completion()
      }
      return item
    }
    list.updateSections([CPListSection(items: items)])
  }

  private func select(_ id: Place.ID) {
    guard let place = places.places.first(where: { $0.id == id }) else { return }
    places.narrate(place)
  }

  /// Keeps the car's lists in step with the shared model, whichever screen made the change.
  private func observePlaces() {
    withObservationTracking {
      _ = places.places
      _ = places.narrator.speakingID
      _ = places.routeSummary
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.interfaceController != nil else { return }
        self.updateRoot()
        self.updateList()
        self.observePlaces()
      }
    }
  }
}
