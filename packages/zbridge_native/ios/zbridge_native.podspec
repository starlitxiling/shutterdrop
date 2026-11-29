Pod::Spec.new do |s|
  s.name             = 'zbridge_native'
  s.version          = '0.1.0'
  s.summary          = 'Native USB-C ImageCaptureCore, NEHotspot, Photos, and CoreBluetooth bridge for Z-Bridge.'
  s.description      = <<-DESC
Cross-platform native camera transport and media saver plugin for Nikon Z cameras on iOS.
                       DESC
  s.homepage         = 'https://github.com/zbridge-dev/z-bridge'
  s.license          = { :file => '../../LICENSE' }
  s.author           = { 'Z-Bridge Contributors' => 'dev@zbridge.app' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency       'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'

  s.frameworks = 'ImageCaptureCore', 'CoreBluetooth', 'CoreLocation', 'Photos', 'NetworkExtension'

  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
end
