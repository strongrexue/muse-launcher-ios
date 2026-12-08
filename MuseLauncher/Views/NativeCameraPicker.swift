import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native camera fallback. WKWebView's own Take Photo picker still crashes
/// on this phone even though NSCameraUsageDescription / NSMicrophoneUsageDescription
/// are in Info.plist (verified in the repo; CI now also checks the built
/// app's Info.plist and fails the build if the keys are missing). Until
/// the WK crash is diagnosed from a crash log, this button gives a working
/// camera path: it opens UIImagePickerController directly, saves to the
/// Photo Library, and the user then attaches the photo via the + menu's
/// Photo Library entry, which works.
struct NativeCameraPicker: UIViewControllerRepresentable {
    var onComplete: (Bool, String) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onComplete: (Bool, String) -> Void

        init(onComplete: @escaping (Bool, String) -> Void) {
            self.onComplete = onComplete
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let mediaType = info[.mediaType] as? String ?? ""
            if mediaType == UTType.image.identifier, let image = info[.originalImage] as? UIImage {
                UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                onComplete(true, "照片已保存到相册，点 + 选照片图库发给 Muse")
            } else if mediaType == UTType.movie.identifier, let url = info[.mediaURL] as? URL {
                UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
                onComplete(true, "视频已保存到相册，点 + 选照片图库发给 Muse")
            } else {
                onComplete(false, "没拿到照片或视频")
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onComplete(false, "")
        }
    }
}
