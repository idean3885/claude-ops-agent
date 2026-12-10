import Foundation
@objc protocol Probe { func ping(_ reply: @escaping (String) -> Void) }
