import CoreLocation
import Foundation

/// Тип места на карте студента. Список расширяемый — новые типы добавляются сюда,
/// UI подхватывает иконку и название автоматически.
enum CampusPlaceType: String, Codable, CaseIterable, Identifiable {
    case building
    case dormitory
    case socialService
    case militaryOffice
    case medicalCenter
    case deanOffice
    case library
    case food
    case pharmacy
    case transport
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .building: return "Учебный корпус"
        case .dormitory: return "Общежитие"
        case .socialService: return "Социальная служба"
        case .militaryOffice: return "Военкомат"
        case .medicalCenter: return "Медпункт"
        case .deanOffice: return "Деканат"
        case .library: return "Библиотека"
        case .food: return "Где поесть"
        case .pharmacy: return "Аптека"
        case .transport: return "Транспорт"
        case .other: return "Другое"
        }
    }

    var systemImage: String {
        switch self {
        case .building: return "building.columns"
        case .dormitory: return "house"
        case .socialService: return "person.2"
        case .militaryOffice: return "shield"
        case .medicalCenter: return "cross.case"
        case .deanOffice: return "text.book.closed"
        case .library: return "books.vertical"
        case .food: return "fork.knife"
        case .pharmacy: return "cross.case.fill"
        case .transport: return "tram.fill"
        case .other: return "mappin"
        }
    }

    /// Короткая метка для булавки на карте.
    var marker: String {
        switch self {
        case .building: return "К"
        case .dormitory: return "О"
        case .socialService: return "С"
        case .militaryOffice: return "В"
        case .medicalCenter: return "М"
        case .deanOffice: return "Д"
        case .library: return "Б"
        case .food: return "Е"
        case .pharmacy: return "А"
        case .transport: return "М"
        case .other: return "•"
        }
    }
}

struct CampusPlace: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    /// Короткая подпись для карты («Корпус №5», «Общежитие 63»).
    var shortName: String?
    let type: CampusPlaceType
    let address: String
    let latitude: Double?
    let longitude: Double?
    let workingHours: String?
    let phone: String?
    let note: String?
    /// True — координаты/адрес пока демонстрационные, реальных данных в источнике нет.
    let isDemo: Bool

    init(
        id: String,
        name: String,
        shortName: String? = nil,
        type: CampusPlaceType,
        address: String,
        latitude: Double? = nil,
        longitude: Double? = nil,
        workingHours: String? = nil,
        phone: String? = nil,
        note: String? = nil,
        isDemo: Bool = false
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.type = type
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.workingHours = workingHours
        self.phone = phone
        self.note = note
        self.isDemo = isDemo
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var searchText: String {
        [name, address, type.title, note ?? ""].joined(separator: " ").lowercased()
    }
}
