/// Standard PTP/MTP and multi-brand vendor extension constants (USB + PTP/IP).
abstract final class PtpOpcodes {
  static const int getDeviceInfo = 0x1001;
  static const int openSession = 0x1002;
  static const int closeSession = 0x1003;
  static const int getStorageIds = 0x1004;
  static const int getStorageInfo = 0x1005;
  static const int getNumObjects = 0x1006;
  static const int getObjectHandles = 0x1007;
  static const int getObjectInfo = 0x1008;
  static const int getObject = 0x1009;
  static const int getThumb = 0x100A;
  static const int getPartialObject = 0x101B;

  /// Android / MTP 64-bit extension for >4GB files & large RAW properties.
  static const int getPartialObject64 = 0x95C1;
  static const int getObjectPropValue = 0x9803;

  /// MTP bulk metadata query (vastly reduces roundtrips over Wi-Fi/USB).
  static const int getObjectPropList = 0x9805;

  /// Nikon vendor extensions: large preview JPEG, 64-bit file size (>4 GiB),
  /// and 64-bit partial object streaming (`PTP_OC_NIKON_GetPartialObjectEx`).
  static const int nikonGetLargeThumb = 0x90C4;
  static const int nikonGetObjectSize = 0x9421;
  static const int nikonGetPartialObjectEx = 0x9431;

  static String nameOf(int opcode) {
    return switch (opcode) {
      getDeviceInfo => 'GetDeviceInfo',
      openSession => 'OpenSession',
      closeSession => 'CloseSession',
      getStorageIds => 'GetStorageIDs',
      getStorageInfo => 'GetStorageInfo',
      getNumObjects => 'GetNumObjects',
      getObjectHandles => 'GetObjectHandles',
      getObjectInfo => 'GetObjectInfo',
      getObject => 'GetObject',
      getThumb => 'GetThumb',
      getPartialObject => 'GetPartialObject',
      getPartialObject64 => 'GetPartialObject64',
      getObjectPropValue => 'GetObjectPropValue',
      getObjectPropList => 'GetObjectPropList',
      nikonGetLargeThumb => 'NikonGetLargeThumb',
      nikonGetObjectSize => 'NikonGetObjectSize',
      nikonGetPartialObjectEx => 'NikonGetPartialObjectEx',
      _ => '0x${opcode.toRadixString(16).padLeft(4, '0').toUpperCase()}',
    };
  }
}

abstract final class PtpResponseCodes {
  static const int ok = 0x2001;
  static const int generalError = 0x2002;
  static const int sessionNotOpen = 0x2003;
  static const int invalidTransactionId = 0x2004;
  static const int operationNotSupported = 0x2005;
  static const int parameterNotSupported = 0x2006;
  static const int incompleteTransfer = 0x2007;
  static const int invalidStorageId = 0x2008;
  static const int invalidObjectHandle = 0x2009;
  static const int noThumbnailPresent = 0x200A;
  static const int deviceBusy = 0x2019;
  static const int invalidParameter = 0x201D;
  static const int sessionAlreadyOpen = 0x201E;
  static const int transactionCancelled = 0x201F;

  static String nameOf(int code) {
    return switch (code) {
      ok => 'OK',
      generalError => 'GeneralError',
      sessionNotOpen => 'SessionNotOpen',
      invalidTransactionId => 'InvalidTransactionID',
      operationNotSupported => 'OperationNotSupported',
      parameterNotSupported => 'ParameterNotSupported',
      incompleteTransfer => 'IncompleteTransfer',
      invalidStorageId => 'InvalidStorageID',
      invalidObjectHandle => 'InvalidObjectHandle',
      noThumbnailPresent => 'NoThumbnailPresent',
      deviceBusy => 'DeviceBusy',
      invalidParameter => 'InvalidParameter',
      sessionAlreadyOpen => 'SessionAlreadyOpen',
      transactionCancelled => 'TransactionCancelled',
      _ => '0x${code.toRadixString(16).padLeft(4, '0').toUpperCase()}',
    };
  }
}

abstract final class PtpEventCodes {
  static const int objectAdded = 0x4002;
  static const int objectRemoved = 0x4003;
  static const int storeAdded = 0x4004;
  static const int storeRemoved = 0x4005;
  static const int devicePropChanged = 0x4006;
  static const int captureComplete = 0x400D;

  static String nameOf(int code) {
    return switch (code) {
      objectAdded => 'ObjectAdded',
      objectRemoved => 'ObjectRemoved',
      storeAdded => 'StoreAdded',
      storeRemoved => 'StoreRemoved',
      devicePropChanged => 'DevicePropChanged',
      captureComplete => 'CaptureComplete',
      _ => '0x${code.toRadixString(16).padLeft(4, '0').toUpperCase()}',
    };
  }
}

abstract final class PtpObjectFormats {
  static const int undefinedRaw = 0x3000;
  static const int association = 0x3001;
  static const int mov = 0x300D;
  static const int tiffEp = 0x3800; // NEF / ARW / 3FR commonly reported as 0x3800 or 0x3000
  static const int jpeg = 0x3801;
  static const int dng = 0x3811;
  static const int heif = 0x3812;
  static const int raf = 0xB101;
  static const int rw2 = 0xB102;
  static const int cr3 = 0xB108;
  static const int mp4 = 0xB982;
}

abstract final class PtpObjectPropCodes {
  static const int storageId = 0xDC01;
  static const int objectFormat = 0xDC02;
  static const int protectionStatus = 0xDC03;
  static const int objectCompressedSize = 0xDC04;
  static const int objectFileName = 0xDC07;
  static const int dateCreated = 0xDC08;
  static const int parentObject = 0xDC0B;
  static const int imagePixWidth = 0xDC87;
  static const int imagePixHeight = 0xDC88;
}

abstract final class PtpDataTypes {
  static const int uint16 = 0x0004;
  static const int uint32 = 0x0006;
  static const int uint64 = 0x0008;
  static const int string = 0xFFFF;
}

abstract final class CameraProtocolConstants {
  static const int nikonVendorId = 0x04B0;
  static const int sonyVendorId = 0x054C;
  static const int canonVendorId = 0x04A9;
  static const int fujifilmVendorId = 0x04CB;
  static const int hasselbladVendorId = 0x1D5C;

  static const int defaultPtpIpPort = 15740;
  static const int fujifilmPtpIpPort = 55740;
  static const int defaultFtpPort = 2121;
  static const int defaultCcapiPort = 8080;
  static const int defaultSonyHttpPort = 8080;

  static const String defaultCameraIp = '192.168.1.1';
  static const int slot1StorageId = 0x00010001;
  static const int slot2StorageId = 0x00020001;
  static const int allStorages = 0xFFFFFFFF;
  static const int allFormats = 0x00000000;
  static const int rootAssociation = 0xFFFFFFFF;
}
