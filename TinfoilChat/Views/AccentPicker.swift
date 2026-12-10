//
//  AccentPicker.swift
//  TinfoilChat
//
//  The accents as swatches, each drawn in its own preset, with the chosen
//  one ringed and checked. The swatches show no names; assistive technology
//  reads them.
//

import SwiftUI

struct AccentPicker: View {
    let selection: Accent
    let onSelect: (Accent) -> Void

    private typealias Layout = Constants.AccentPicker

    var body: some View {
        HStack(spacing: Layout.swatchSpacing) {
            ForEach(Accent.choices, id: \.self) { accent in
                let selected = accent == selection
                Button {
                    onSelect(accent)
                } label: {
                    Circle()
                        .fill(accent.primary)
                        .frame(width: Layout.swatchSize, height: Layout.swatchSize)
                        .overlay {
                            if selected {
                                Image(tinfoil: .checkmark)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: Layout.checkmarkSize, height: Layout.checkmarkSize)
                                    .foregroundStyle(accent.primaryForeground)
                            }
                        }
                        .padding(Layout.ringGap + Layout.ringWidth)
                        .overlay {
                            Circle()
                                .strokeBorder(selected ? Color.primary : .clear, lineWidth: Layout.ringWidth)
                        }
                        .frame(minWidth: Layout.hitTargetSize, minHeight: Layout.hitTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(accent.accessibilityName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
