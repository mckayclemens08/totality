import Foundation

struct MailDeliveryRow: Identifiable {
    enum Status { case delivered, waiting, failed }
    let id = UUID()
    let title: String
    let detail: String
    let status: Status
    let address: String

    init(subject: String, recipient: MailSendResult.Recipient) {
        address = recipient.address.address
        title = subject.isEmpty || !recipient.outcome.left ? "To " + address : subject
        switch recipient.outcome {
        case .delivered:
            status = .delivered
            detail = "Delivered to " + (recipient.address.name.split(separator: " ").first.map(String.init) ?? recipient.address.address)
        case .mayHaveSent, .sentOutside:
            status = .waiting
            detail = "No reply yet"
        default:
            status = .failed
            detail = MailWording.outcome(recipient.outcome)
        }
    }

    init(message: MailMessage) {
        address = message.to.map(\.address).joined(separator: ", ")
        title = message.subject.isEmpty ? "To " + address : message.subject
        switch message.delivery {
        case .fine:
            status = .waiting
            detail = "No reply yet"
        case .notSent(let reason):
            status = .failed
            detail = "Not sent: " + reason
        case .bounced(let reason):
            status = .failed
            detail = "Couldn't be delivered: " + reason
        }
    }
}
