// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import MIME
import NIOIMAPCore

extension [EmailAddressListElement] {
    var addresses: [EmailAddressProtocol] { map { $0.address } }
}

extension EmailAddressListElement {
    var address: EmailAddressProtocol {
        switch self {
        case .singleAddress(let address): EmailAddress(stringLiteral: "\(address)")
        case .group(let group): EmailAddress.Group(group.children.map { EmailAddress(stringLiteral: "\($0)") }, label: "\(group)")
        }
    }
}

extension NIOIMAPCore.EmailAddressGroup: @retroactive CustomStringConvertible {

    // MARK: CustomStringConvertible
    public var description: String {
        let description: String = String(decoding: groupName, as: UTF8.self)
        return (try? description.headerDecoded()) ?? description
    }
}

extension NIOIMAPCore.EmailAddress: @retroactive CustomStringConvertible {

    // MARK: CustomStringConvertible
    public var description: String {
        guard let mailboxBytes = mailbox, !mailboxBytes.isEmpty,
            let hostBytes = host, !hostBytes.isEmpty
        else {
            return ""
        }
        let mailbox: String = String(decoding: mailboxBytes, as: UTF8.self)
        let host: String = String(decoding: hostBytes, as: UTF8.self)
        let description: String = "\(mailbox)@\(host)"
        if let personNameBytes = personName {
            let personName: String = String(decoding: personNameBytes, as: UTF8.self)
            if let decoded: String = try? personName.headerDecoded(), !decoded.isEmpty {
                return "\(decoded) <\(description)>"
            }
        }
        return description
    }
}
