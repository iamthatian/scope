#if JOURNAL
  import Foundation
  import SwiftUI
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  enum ExternalMapProvider: String, CaseIterable, Identifiable, Codable {
    case appleMaps = "apple"
    case naverMap = "naver"
    case kakaoMap = "kakao"
    case googleMaps = "google"

    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .appleMaps: "Apple Maps"
      case .naverMap: "Naver Map"
      case .kakaoMap: "KakaoMap"
      case .googleMaps: "Google Maps"
      }
    }

    var systemImage: String {
      switch self {
      case .appleMaps: "map"
      case .naverMap: "location.north.circle"
      case .kakaoMap: "mappin.and.ellipse"
      case .googleMaps: "globe"
      }
    }
  }

  enum MapProviderAdapter {
    static let preferenceKey = "HaruPreferredMapProvider"

    static var preferredProvider: ExternalMapProvider {
      get {
        let raw = UserDefaults.standard.string(forKey: preferenceKey) ?? ExternalMapProvider.appleMaps.rawValue
        return ExternalMapProvider(rawValue: raw) ?? .appleMaps
      }
      set {
        UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey)
      }
    }

    /// Build a native URL (and web fallback) for opening a place or coordinates in an external map provider.
    static func urls(for place: PlaceEntry, provider: ExternalMapProvider) -> (primary: URL?, fallback: URL?) {
      let encodedName = place.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
      let query = [place.name, place.address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
      let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? encodedName

      // If the user explicitly stored a provider-specific link matching this provider, prefer it.
      if let raw = place.providerURL, let stored = URL(string: raw),
        place.providerName?.lowercased() == provider.displayName.lowercased()
      {
        return (stored, stored)
      }

      switch provider {
      case .appleMaps:
        if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
          let url = URL(string: "https://maps.apple.com/?ll=\(lat),\(lon)&q=\(encodedName)")
          return (url, url)
        }
        let url = URL(string: "https://maps.apple.com/?q=\(encodedQuery)")
        return (url, url)

      case .naverMap:
        let appName = "dev.ianpark.haru-journal"
        if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
          let native = URL(string: "nmap://place?lat=\(lat)&lng=\(lon)&name=\(encodedName)&appname=\(appName)")
          let web = URL(string: "https://map.naver.com/p/search/\(encodedQuery)")
          return (native, web)
        }
        let native = URL(string: "nmap://search?query=\(encodedQuery)&appname=\(appName)")
        let web = URL(string: "https://map.naver.com/p/search/\(encodedQuery)")
        return (native, web)

      case .kakaoMap:
        if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
          let native = URL(string: "kakaomap://look?p=\(lat),\(lon)")
          let web = URL(string: "https://map.kakao.com/link/map/\(encodedName),\(lat),\(lon)")
          return (native, web)
        }
        let native = URL(string: "kakaomap://search?q=\(encodedQuery)")
        let web = URL(string: "https://map.kakao.com/link/search/\(encodedQuery)")
        return (native, web)

      case .googleMaps:
        if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
          let url = URL(string: "https://www.google.com/maps/search/?api=1&query=\(lat),\(lon)")
          return (url, url)
        }
        let url = URL(string: "https://www.google.com/maps/search/?api=1&query=\(encodedQuery)")
        return (url, url)
      }
    }

    @MainActor
    static func open(_ place: PlaceEntry, provider: ExternalMapProvider? = nil) {
      let target = provider ?? preferredProvider
      let pair = urls(for: place, provider: target)
      #if os(macOS)
        if let primary = pair.primary, NSWorkspace.shared.urlForApplication(toOpen: primary) != nil {
          NSWorkspace.shared.open(primary)
        } else if let fallback = pair.fallback {
          NSWorkspace.shared.open(fallback)
        }
      #else
        if let primary = pair.primary {
          UIApplication.shared.open(primary, options: [:]) { success in
            if !success, let fallback = pair.fallback, fallback != primary {
              UIApplication.shared.open(fallback)
            }
          }
        } else if let fallback = pair.fallback {
          UIApplication.shared.open(fallback)
        }
      #endif
    }

    /// Parse a pasted or shared map URL (Naver Map, KakaoMap, Google Maps, Apple Maps) into a PlaceEntry.
    /// Keeps provider-specific links separate from independently captured coordinates.
    static func parseSharedLink(_ raw: String, fallbackName: String = "") -> PlaceEntry? {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let url = URL(string: trimmed), let host = url.host?.lowercased() else { return nil }
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
      let queryItems = components?.queryItems ?? []
      func param(_ names: [String]) -> String? {
        for name in names {
          if let v = queryItems.first(where: { $0.name.lowercased() == name })?.value, !v.isEmpty {
            return v.removingPercentEncoding ?? v
          }
        }
        return nil
      }

      let provider: ExternalMapProvider
      if host.contains("naver") || url.scheme == "nmap" {
        provider = .naverMap
      } else if host.contains("kakao") || host.contains("kko.to") || url.scheme == "kakaomap" {
        provider = .kakaoMap
      } else if host.contains("google") || host.contains("goo.gl") {
        provider = .googleMaps
      } else if host.contains("apple.com") {
        provider = .appleMaps
      } else {
        return nil
      }

      var extractedName = param(["name", "q", "query", "title"]) ?? ""
      if extractedName.isEmpty {
        let lastSegment = url.lastPathComponent.removingPercentEncoding ?? ""
        if !lastSegment.isEmpty && lastSegment != "/" && !lastSegment.hasPrefix("@") {
          extractedName = lastSegment.replacingOccurrences(of: "+", with: " ")
        }
      }
      if extractedName.isEmpty {
        extractedName = fallbackName.isEmpty ? "\(provider.displayName) Place" : fallbackName
      }

      // Only extract coordinates for non-Kakao links (respecting Kakao's API/data restriction with competing map renderers).
      var lat: Double?
      var lon: Double?
      if provider != .kakaoMap {
        if let ll = param(["ll", "q", "query"]) {
          let parts = ll.split(separator: ",")
          if parts.count == 2,
            let parsedLat = Double(parts[0].trimmingCharacters(in: .whitespaces)),
            let parsedLon = Double(parts[1].trimmingCharacters(in: .whitespaces)),
            (-90.0...90.0).contains(parsedLat), (-180.0...180.0).contains(parsedLon)
          {
            lat = parsedLat
            lon = parsedLon
          }
        } else if let latStr = param(["lat"]), let lonStr = param(["lng", "lon"]),
          let parsedLat = Double(latStr), let parsedLon = Double(lonStr),
          (-90.0...90.0).contains(parsedLat), (-180.0...180.0).contains(parsedLon)
        {
          lat = parsedLat
          lon = parsedLon
        }
      }

      return PlaceEntry(
        name: extractedName,
        latitude: lat,
        longitude: lon,
        recordedAt: Date(),
        providerName: provider.displayName,
        providerURL: trimmed
      )
    }
  }
#endif
