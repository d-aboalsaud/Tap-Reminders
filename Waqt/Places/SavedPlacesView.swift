import SwiftUI
import SwiftData
import MapKit

struct SavedPlacesView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var geofence: GeofenceManager
    @Query(sort: \SavedPlace.name) private var places: [SavedPlace]
    @Query private var reminders: [Reminder]

    @State private var editingPlace: SavedPlace?
    @State private var showAdd = false
    @State private var addingStay: StayedPlace?
    @State private var showActionButtonGuide = false
    @ObservedObject private var visits = VisitStore.shared
    @State private var pendingDeletion: SavedPlace?

    var body: some View {
        NavigationStack {
            List {
                if places.isEmpty {
                    RippleEmptyState(
                        icon: "mappin.and.ellipse",
                        title: "No saved places",
                        message: "Add places like Home or Work so you can say “remind me at Work”."
                    )
                    .listRowSeparator(.hidden)
                }
                ActionButtonTip { showActionButtonGuide = true }
                suggestionSection
                ForEach(places) { place in
                    Button {
                        editingPlace = place
                    } label: {
                        HStack(spacing: 12) {
                            Map(initialPosition: .region(MKCoordinateRegion(
                                center: place.coordinate,
                                latitudinalMeters: place.radius * 5,
                                longitudinalMeters: place.radius * 5
                            ))) {
                                Marker(place.name, coordinate: place.coordinate)
                                    .tint(Color.tapBlue)
                            }
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .allowsHitTesting(false)
                            .id("\(place.latitude)-\(place.longitude)")

                            PlaceIcon(icon: place.icon)
                                .font(.title2)
                                .foregroundStyle(Color.primary)
                                .frame(width: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.name).foregroundStyle(.primary)
                                Text("Radius \(Int(place.radius)) m · \(affectedReminders(for: place).count) reminder(s)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            requestDeletion(place)
                        }
                    }
                }
            }
            .navigationTitle("Places")
            .sheet(isPresented: $showActionButtonGuide) { ActionButtonGuide() }
            .fullScreenCover(item: $addingStay) { stay in
                PlaceEditView(place: nil, suggestion: PickedSpot(
                    name: stay.name ?? "",
                    coordinate: CLLocationCoordinate2D(latitude: stay.latitude, longitude: stay.longitude),
                    radius: 150
                ))
            }
            .toolbar {
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("addPlaceButton")
            }
            .fullScreenCover(isPresented: $showAdd) {
                PlaceEditView(place: nil)
            }
            .fullScreenCover(item: $editingPlace) { place in
                PlaceEditView(place: place)
            }
            .confirmationDialog(
                deletionWarningTitle,
                isPresented: Binding(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete place and its reminders' location condition", role: .destructive) {
                    confirmDeletion()
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            } message: {
                if let place = pendingDeletion {
                    let affected = affectedReminders(for: place)
                    if affected.isEmpty {
                        Text("No reminders use this place.")
                    } else {
                        Text(affected.map { "• \($0.content)" }.joined(separator: "\n"))
                    }
                }
            }
        }
    }

    // MARK: - "You stayed here" suggestions

    @ViewBuilder
    private var suggestionSection: some View {
        let stays = visits.suggestions(excluding: places)
        if !stays.isEmpty {
            Section("Suggested for you") {
                ForEach(stays) { stay in
                    HStack(spacing: 12) {
                        Button {
                            addingStay = stay
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(Color.tapBlue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Add \(stay.name ?? "this place") to your places")
                                        .foregroundStyle(Color.primary)
                                    Text(stay.stayText)
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)

                        Button {
                            visits.dismiss(stay)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Don't suggest this place")
                    }
                }
            }
            .task(id: stays.map(\.id)) { await visits.loadNames(for: stays) }
        }
        Section {
            Toggle("Suggest places I stay at", isOn: Binding(
                get: { visits.isEnabled },
                set: { on in
                    visits.setEnabled(on)
                    if on { geofence.requestPermissions() }
                }
            ))
        } footer: {
            Text("Waqt notices where you stay for 3 hours or more. This stays on your iPhone, and turning it off erases it.")
        }
    }

    private var deletionWarningTitle: String {
        guard let place = pendingDeletion else { return "" }
        let count = affectedReminders(for: place).count
        return count == 0
            ? "Delete “\(place.name)”?"
            : "Deleting “\(place.name)” affects \(count) reminder\(count == 1 ? "" : "s")"
    }

    private func affectedReminders(for place: SavedPlace) -> [Reminder] {
        reminders.filter { $0.savedPlace?.id == place.id && !$0.isResolved }
    }

    private func requestDeletion(_ place: SavedPlace) {
        pendingDeletion = place
    }

    private func confirmDeletion() {
        guard let place = pendingDeletion else { return }
        for reminder in reminders where reminder.savedPlace?.id == place.id {
            geofence.stopMonitoring(reminder)
            reminder.savedPlace = nil
            reminder.triggerType = nil
            reminder.locationDelayMinutes = nil
            reminder.resetLocationFired()
            // A reminder must keep at least one condition; if the place was its
            // only condition, keep it visible in the list so the user re-homes it.
            RaceCoordinator.activate(reminder, geofence: geofence)
        }
        context.delete(place)
        try? context.save()
        pendingDeletion = nil
    }
}
