Pod::Spec.new do |s|
  s.name             = 'shutterdrop_native'
  s.version          = '0.2.0'
  s.summary          = 'Native multi-brand USB-C ImageCaptureCore, NEHotspot, Photos, UIActivityViewController, and CoreBluetooth bridge for ShutterDrop.'
  s.description      = <<-DESC
Cross-platform native camera transport, gallery saver, and share bridge for Hasselblad, Sony, Nikon, Canon, and Fujifilm cameras on iOS.
                       DESC
  s.homepage         = 'https://github.com/shutterdrop-dev/shutterdrop'
  s.license          = { :file => '../../LICENSE' }
  s.author           = { 'ShutterDrop Contributors' => 'dev@shutterdrop.app' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency       'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'

  s.frameworks = 'ImageCaptureCore', 'CoreBluetooth', 'CoreLocation', 'Photos', 'NetworkExtension', 'UIKit'

  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
end
