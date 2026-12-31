import AsterKit
import Contacts
import Foundation

struct ContactCard: Sendable, Hashable {
    var name: String
    var organization: String = ""
    var emails: [String] = []
    var phones: [String] = []
    var birthday: String = ""
}
protocol ContactService: Sendable {
    func find(_ text: String) async throws -> [ContactCard]
}

/// The Contacts app, read only. Private notes and home addresses are never read.
struct ContactBook: ContactService {
    func find(_ text: String) async throws -> [ContactCard] {
        try Permission.contacts.require()
        let predicate = text.contains("@") ? CNContact.predicateForContacts(matchingEmailAddress: text)
            : text.contains(where: \.isNumber) ? CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: text)) : CNContact.predicateForContacts(matchingName: text)
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)] + [CNContactOrganizationNameKey, CNContactEmailAddressesKey, CNContactPhoneNumbersKey, CNContactBirthdayKey].map { $0 as any CNKeyDescriptor }
        do { return try CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys).map(Self.card) } catch {
            throw AsterError(.storage, LF("No se han podido leer los contactos: %@", error.localizedDescription))
        }
    }
    private static func card(_ contact: CNContact) -> ContactCard {
        let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
        let birthday = contact.birthday.flatMap { day in day.month.flatMap { month in day.day.map { "\(day.year.map { "\($0)-" } ?? "")\(month)-\($0)" } } } ?? ""
        return ContactCard(name: name, organization: contact.organizationName, emails: contact.emailAddresses.map { labeled($0.label, $0.value as String) },
                           phones: contact.phoneNumbers.map { labeled($0.label, $0.value.stringValue) }, birthday: birthday)
    }
    private static func labeled(_ label: String?, _ value: String) -> String { label.map { "\(value) (\(CNLabeledValue<NSString>.localizedString(forLabel: $0)))" } ?? value }
}
