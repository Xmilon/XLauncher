import MapKit
import SwiftUI

@main struct AtlasApp: App {
    var body: some Scene {
        WindowGroup { AtlasView() }
    }
}

struct AtlasView: View {
    private struct Spot { let name: String; let coordinate: CLLocationCoordinate2D }

    @State private var camera = MapCameraPosition.region(.init(center: .init(latitude: 45, longitude: 10), span: .init(latitudeDelta: 25, longitudeDelta: 25)))
    @State private var query = ""
    @State private var searching = false
    @State private var results: [Place] = []
    @State private var spot: Spot?
    @State private var forecast: Forecast?
    @State private var problem: String?
    @State private var locator = Locator()

    var body: some View {
        NavigationStack {
            Map(position: $camera) {
                if let spot { Marker(spot.name, coordinate: spot.coordinate).tint(.teal) }
            }
            .mapStyle(.standard(elevation: .realistic))
            .safeAreaInset(edge: .bottom) { card }
            .navigationTitle("Atlas")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: "City or place")
            .searchSuggestions {
                ForEach(results) { place in
                    Button { Task { await show(place.name, place.coordinate) } } label: {
                        VStack(alignment: .leading) {
                            Text(place.name)
                            Text(place.region).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .toolbar { Button("My location", systemImage: "location.fill") { Task { await locate() } } }
            .task(id: query) { await search() }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {}
        }
        .tint(.teal)
    }

    @ViewBuilder private var card: some View {
        if let spot, let forecast {
            let now = Weather.describe(forecast.current.weather_code)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading) {
                        Text(spot.name).font(.title3.bold())
                        Text("\(now.text), wind \(Int(forecast.current.wind_speed_10m.rounded())) km/h").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: now.symbol).symbolRenderingMode(.multicolor).font(.title)
                    Text("\(Int(forecast.current.temperature_2m.rounded()))°").font(.largeTitle.bold())
                }
                HStack {
                    ForEach(forecast.daily.time.indices, id: \.self) { day in
                        VStack(spacing: 4) {
                            Text(weekday(forecast.daily.time[day])).font(.caption)
                            Image(systemName: Weather.describe(forecast.daily.weather_code[day]).symbol).symbolRenderingMode(.multicolor)
                            Text("\(Int(forecast.daily.temperature_2m_max[day].rounded()))° \(Int(forecast.daily.temperature_2m_min[day].rounded()))°").font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                Link("Weather data by Open-Meteo.com", destination: URL(string: "https://open-meteo.com/")!).font(.caption2)
            }
            .padding(18)
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
            .padding()
        }
    }

    private func weekday(_ day: String) -> String {
        (try? Date(day, strategy: .iso8601.year().month().day()))?.formatted(.dateTime.weekday(.abbreviated)) ?? day
    }

    private func search() async {
        let name = query.trimmingCharacters(in: .whitespaces)
        guard name.count > 1 else { results = []; return }
        // Wait for a pause in typing; a new letter cancels this task.
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        do { results = try await Weather.search(name) } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func locate() async {
        do { await show("My location", try await locator.locate()) } catch is CancellationError {} catch {
            problem = "Could not find your location. Check this app's permissions in XLauncher."
        }
    }

    private func show(_ name: String, _ coordinate: CLLocationCoordinate2D) async {
        query = ""
        searching = false
        do {
            let forecast = try await Weather.forecast(latitude: coordinate.latitude, longitude: coordinate.longitude)
            spot = Spot(name: name, coordinate: coordinate)
            self.forecast = forecast
            withAnimation { camera = .region(.init(center: coordinate, span: .init(latitudeDelta: 0.3, longitudeDelta: 0.3))) }
            // XLauncher's widget. Only set when XLauncher opened this app.
            if let widget = ProcessInfo.processInfo.environment["XLAUNCHER_WIDGET"] {
                let content = ["title": name, "text": "\(Int(forecast.current.temperature_2m.rounded()))°, \(Weather.describe(forecast.current.weather_code).text)"]
                try? JSONEncoder().encode(content).write(to: URL(filePath: widget), options: .atomic)
            }
        } catch { problem = error.localizedDescription }
    }
}
