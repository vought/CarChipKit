//
//  Item.swift
//  CarChip Reader
//
//  Created by Doug Broussard on 9/21/26.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
