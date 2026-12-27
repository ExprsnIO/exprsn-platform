#if os(iOS)
import ExprsnDesign
import SwiftUI
import VisionKit

/// The camera, looking for a QR code.
struct QRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    /// False on hardware without a suitable camera, and in the Simulator.
    @MainActor
    static var isSupported: Bool { DataScannerViewController.isSupported }

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        guard !scanner.isScanning, DataScannerViewController.isAvailable else { return }
        try? scanner.startScanning()
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void
        private var didScan = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard !didScan else { return }
            for case let .barcode(barcode) in addedItems {
                guard let payload = barcode.payloadStringValue else { continue }
                didScan = true
                dataScanner.stopScanning()
                onScan(payload)
                return
            }
        }
    }
}

/// The scanner with a way out, and an explanation when the camera is denied.
struct QRScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onScan: (String) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isAvailable {
                    QRScannerView(onScan: onScan)
                        .ignoresSafeArea()
                } else {
                    ContentUnavailableView {
                        Label("Camera Unavailable", systemImage: "camera.fill")
                    } description: {
                        Text("Allow camera access for Exprsn in Settings to scan QR codes.")
                    } actions: {
                        if let settings = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: settings)
                        }
                    }
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
#endif
