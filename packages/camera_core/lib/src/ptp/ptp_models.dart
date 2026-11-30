import 'dart:typed_data';

import 'ptp_buffer.dart';
import 'ptp_constants.dart';

class PtpException implements Exception {
  PtpException(
    this.message, {
    this.responseCode,
    this.opcode,
  });

  final String message;
  final int? responseCode;
  final int? opcode;

  @override
  String toString() {
    final opStr = opcode != null ? ' opcode=${PtpOpcodes.nameOf(opcode!)}' : '';
    final codeStr = responseCode != null
        ? ' code=${PtpResponseCodes.nameOf(responseCode!)}'
        : '';
    return 'PtpException($message$opStr$codeStr)';
  }
}

class PtpDeviceInfo {
  const PtpDeviceInfo({
    required this.standardVersion,
    required this.vendorExtensionId,
    required this.vendorExtensionVersion,
    required this.vendorExtensionDesc,
    required this.functionalMode,
    required this.operationsSupported,
    required this.eventsSupported,
    required this.devicePropertiesSupported,
    required this.captureFormats,
    required this.imageFormats,
    required this.manufacturer,
    required this.model,
    required this.deviceVersion,
    required this.serialNumber,
  });

  final int standardVersion;
  final int vendorExtensionId;
  final int vendorExtensionVersion;
  final String vendorExtensionDesc;
  final int functionalMode;
  final List<int> operationsSupported;
  final List<int> eventsSupported;
  final List<int> devicePropertiesSupported;
  final List<int> captureFormats;
  final List<int> imageFormats;
  final String manufacturer;
  final String model;
  final String deviceVersion;
  final String serialNumber;

  bool supportsOperation(int opcode) => operationsSupported.contains(opcode);

  factory PtpDeviceInfo.fromPtpBytes(PtpReader reader) {
    final standardVersion = reader.readUint16();
    final vendorExtensionId = reader.readUint32();
    final vendorExtensionVersion = reader.readUint16();
    final vendorExtensionDesc = reader.readPtpString();
    final functionalMode = reader.readUint16();
    final operationsSupported = reader.readUint16Array();
    final eventsSupported = reader.readUint16Array();
    final devicePropertiesSupported = reader.readUint16Array();
    final captureFormats = reader.readUint16Array();
    final imageFormats = reader.readUint16Array();
    final manufacturer = reader.readPtpString();
    final model = reader.readPtpString();
    final deviceVersion = reader.readPtpString();
    final serialNumber = reader.readPtpString();
    return PtpDeviceInfo(
      standardVersion: standardVersion,
      vendorExtensionId: vendorExtensionId,
      vendorExtensionVersion: vendorExtensionVersion,
      vendorExtensionDesc: vendorExtensionDesc,
      functionalMode: functionalMode,
      operationsSupported: operationsSupported,
      eventsSupported: eventsSupported,
      devicePropertiesSupported: devicePropertiesSupported,
      captureFormats: captureFormats,
      imageFormats: imageFormats,
      manufacturer: manufacturer,
      model: model,
      deviceVersion: deviceVersion,
      serialNumber: serialNumber,
    );
  }

  Uint8List toPtpBytes() {
    final w = PtpWriter(256);
    w.writeUint16(standardVersion);
    w.writeUint32(vendorExtensionId);
    w.writeUint16(vendorExtensionVersion);
    w.writePtpString(vendorExtensionDesc);
    w.writeUint16(functionalMode);
    w.writeUint16Array(operationsSupported);
    w.writeUint16Array(eventsSupported);
    w.writeUint16Array(devicePropertiesSupported);
    w.writeUint16Array(captureFormats);
    w.writeUint16Array(imageFormats);
    w.writePtpString(manufacturer);
    w.writePtpString(model);
    w.writePtpString(deviceVersion);
    w.writePtpString(serialNumber);
    return w.toBytes();
  }
}

class PtpStorageInfo {
  const PtpStorageInfo({
    required this.storageId,
    required this.storageType,
    required this.filesystemType,
    required this.accessCapability,
    required this.maxCapacityBytes,
    required this.freeSpaceBytes,
    required this.freeSpaceInImages,
    required this.storageDescription,
    required this.volumeLabel,
  });

  final int storageId;
  final int storageType;
  final int filesystemType;
  final int accessCapability;
  final int maxCapacityBytes;
  final int freeSpaceBytes;
  final int freeSpaceInImages;
  final String storageDescription;
  final String volumeLabel;

  int get slotNumber {
    final slot = (storageId >> 16) & 0xFFFF;
    return slot > 0 ? slot : 1;
  }

  String get displayLabel {
    if (storageDescription.trim().isNotEmpty) {
      return storageDescription.trim();
    }
    if (volumeLabel.trim().isNotEmpty) {
      return volumeLabel.trim();
    }
    return '存储槽 $slotNumber';
  }

  factory PtpStorageInfo.fromPtpBytes(int storageId, PtpReader reader) {
    final storageType = reader.readUint16();
    final filesystemType = reader.readUint16();
    final accessCapability = reader.readUint16();
    final maxCapacity = reader.readUint64();
    final freeSpaceBytes = reader.readUint64();
    final freeSpaceInImages = reader.readUint32();
    final storageDescription = reader.readPtpString();
    final volumeLabel = reader.readPtpString();
    return PtpStorageInfo(
      storageId: storageId,
      storageType: storageType,
      filesystemType: filesystemType,
      accessCapability: accessCapability,
      maxCapacityBytes: maxCapacity,
      freeSpaceBytes: freeSpaceBytes,
      freeSpaceInImages: freeSpaceInImages,
      storageDescription: storageDescription,
      volumeLabel: volumeLabel,
    );
  }

  Uint8List toPtpBytes() {
    final w = PtpWriter(128);
    w.writeUint16(storageType);
    w.writeUint16(filesystemType);
    w.writeUint16(accessCapability);
    w.writeUint64(maxCapacityBytes);
    w.writeUint64(freeSpaceBytes);
    w.writeUint32(freeSpaceInImages);
    w.writePtpString(storageDescription);
    w.writePtpString(volumeLabel);
    return w.toBytes();
  }
}

class PtpObjectInfo {
  const PtpObjectInfo({
    required this.storageId,
    required this.objectFormat,
    required this.protectionStatus,
    required this.objectCompressedSize,
    required this.thumbFormat,
    required this.thumbCompressedSize,
    required this.thumbPixWidth,
    required this.thumbPixHeight,
    required this.imagePixWidth,
    required this.imagePixHeight,
    required this.imageBitDepth,
    required this.parentObject,
    required this.associationType,
    required this.associationDesc,
    required this.sequenceNumber,
    required this.filename,
    required this.captureDate,
    required this.modificationDate,
    required this.keywords,
  });

  final int storageId;
  final int objectFormat;
  final int protectionStatus;
  final int objectCompressedSize;
  final int thumbFormat;
  final int thumbCompressedSize;
  final int thumbPixWidth;
  final int thumbPixHeight;
  final int imagePixWidth;
  final int imagePixHeight;
  final int imageBitDepth;
  final int parentObject;
  final int associationType;
  final int associationDesc;
  final int sequenceNumber;
  final String filename;
  final String captureDate;
  final String modificationDate;
  final String keywords;

  factory PtpObjectInfo.fromPtpBytes(PtpReader reader) {
    final storageId = reader.readUint32();
    final objectFormat = reader.readUint16();
    final protectionStatus = reader.readUint16();
    final objectCompressedSize = reader.readUint32();
    final thumbFormat = reader.readUint16();
    final thumbCompressedSize = reader.readUint32();
    final thumbPixWidth = reader.readUint32();
    final thumbPixHeight = reader.readUint32();
    final imagePixWidth = reader.readUint32();
    final imagePixHeight = reader.readUint32();
    final imageBitDepth = reader.readUint32();
    final parentObject = reader.readUint32();
    final associationType = reader.readUint16();
    final associationDesc = reader.readUint32();
    final sequenceNumber = reader.readUint32();
    final filename = reader.readPtpString();
    final captureDate = reader.readPtpString();
    final modificationDate = reader.readPtpString();
    final keywords = reader.readPtpString();
    return PtpObjectInfo(
      storageId: storageId,
      objectFormat: objectFormat,
      protectionStatus: protectionStatus,
      objectCompressedSize: objectCompressedSize,
      thumbFormat: thumbFormat,
      thumbCompressedSize: thumbCompressedSize,
      thumbPixWidth: thumbPixWidth,
      thumbPixHeight: thumbPixHeight,
      imagePixWidth: imagePixWidth,
      imagePixHeight: imagePixHeight,
      imageBitDepth: imageBitDepth,
      parentObject: parentObject,
      associationType: associationType,
      associationDesc: associationDesc,
      sequenceNumber: sequenceNumber,
      filename: filename,
      captureDate: captureDate,
      modificationDate: modificationDate,
      keywords: keywords,
    );
  }

  Uint8List toPtpBytes() {
    final w = PtpWriter(128);
    w.writeUint32(storageId);
    w.writeUint16(objectFormat);
    w.writeUint16(protectionStatus);
    w.writeUint32(objectCompressedSize);
    w.writeUint16(thumbFormat);
    w.writeUint32(thumbCompressedSize);
    w.writeUint32(thumbPixWidth);
    w.writeUint32(thumbPixHeight);
    w.writeUint32(imagePixWidth);
    w.writeUint32(imagePixHeight);
    w.writeUint32(imageBitDepth);
    w.writeUint32(parentObject);
    w.writeUint16(associationType);
    w.writeUint32(associationDesc);
    w.writeUint32(sequenceNumber);
    w.writePtpString(filename);
    w.writePtpString(captureDate);
    w.writePtpString(modificationDate);
    w.writePtpString(keywords);
    return w.toBytes();
  }
}

class PtpEvent {
  const PtpEvent({
    required this.eventCode,
    required this.transactionId,
    required this.params,
  });

  final int eventCode;
  final int transactionId;
  final List<int> params;

  int? get firstParam => params.isNotEmpty ? params[0] : null;
}
