# Capacitor Bluetooth Serial Plugin

Forked from [capacitor-bluetooth-serial](https://github.com/agro1desenvolvimento/capacitor-bluetooth-serial) (archived)

A client implementation for interacting with Bluetooth (serial), using Capacitor.

Supported platforms

- [x] Web (Chromium desktop, Electron) - using the [Web Serial API](https://developer.mozilla.org/docs/Web/API/Web_Serial_API) (since 6.1.0)
- [x] Android
- [ ] iOS

Supported Capacitor versions (the plugin major version follows the Capacitor major version):
- Capacitor 9 : use version 9.x (`npm install @e-is/capacitor-bluetooth-serial@cap9`)
- Capacitor 8 : use version 8.x (`npm install @e-is/capacitor-bluetooth-serial@cap8`)
- Capacitor 7 : use version 7.x (`npm install @e-is/capacitor-bluetooth-serial@cap7`)
- Capacitor 6 : use version 6.x (`npm install @e-is/capacitor-bluetooth-serial@cap6`)
- Capacitor 5 : use version 5.x
- Capacitor 4 : use version 0.6.x
- Capacitor <= 3: Please use [capacitor-bluetooth-serial](https://github.com/agro1desenvolvimento/capacitor-bluetooth-serial) (<= v0.0.3)

Each major version has the same features and fixes (e.g. the web platform, since 6.1.0). Each version requires an app
of the same Capacitor major version:
- 9.x: Android with JDK 21, `minSdkVersion` 26 and `compileSdkVersion` 37 (iOS 16)
- 8.x: Android with JDK 21, `minSdkVersion` 24 and `compileSdkVersion` 36 (iOS 15)
- 7.x: Android with JDK 21, `minSdkVersion` 23 and `compileSdkVersion` 35 (iOS 14)
- 6.x: Android with JDK 17, `minSdkVersion` 22 and `compileSdkVersion` 34 (iOS 13)

Each version is maintained on its own branch: `v6.x` (Capacitor 6), `v7.x` (Capacitor 7), `v8.x` (Capacitor 8),
`develop` (Capacitor 9).
Fixes are done on the oldest supported branch, then merged forward (`v6.x` → `v7.x` → `v8.x` → `develop`).

## Usage

Install the plugin via npm
```
npm install --save @e-is/capacitor-bluetooth-serial
```


```typescript
import {BluetoothSerial} from "@e-is/capacitor-bluetooth-serial";

//...do something with plugin

```

## Web and Electron (since 6.1.0)

The web implementation uses the Web Serial API: Bluetooth Classic devices are reached through their
RFCOMM serial port (Serial Port Profile). **The device must be paired by the OS first.**

- `scan()` lists the Bluetooth serial ports only (other serial ports, e.g. `/dev/ttyS0`, are excluded).
  The device `address` is its MAC address when the platform exposes it (Linux: port name, Windows: device
  instance id), otherwise the port id.
- `readUntil()` has the same semantics as on Android: the data up to the delimiter (included), or an empty
  string if the delimiter has not been received yet.
- `enable()`/`disable()` cannot switch the Bluetooth adapter: `isEnabled()` returns whether Web Serial is available.

### Port chooser (Electron)

Chromium asks the embedder to choose a port (`select-serial-port` session event). To let the plugin list
the ports and select one by itself, the host must expose a `BluetoothSerialPortChooser` (see `definitions.ts`)
as `window.BluetoothSerialPortChooser`.

`connect()` selects the port **before** requesting it (`select(portIdOrMac)`, then `navigator.serial.requestPort()`):
when no request is pending, the host must keep the selection, and apply it as soon as the port is listed.
Each Chromium callback must be called only once. Example in Electron:

```typescript
// Main process
let ports: Electron.SerialPort[] = [];
let pendingCallback: ((portId: string) => void) | null = null;
let preselected: string | null | undefined; // undefined = no selection in advance

const matches = (port: Electron.SerialPort, key: string) => port.portId === key || port.portName === key; // portName = MAC (Linux)

function select(key: string | null): boolean {
  if (!pendingCallback) {
    preselected = key; // No pending request: apply to the next one
    return false;
  }
  const port = key ? ports.find((p) => matches(p, key)) : undefined;
  if (key && !port) {
    preselected = key; // Not listed yet: select it when listed
    return false;
  }
  const callback = pendingCallback;
  pendingCallback = null;
  preselected = undefined;
  callback(port?.portId || ''); // '' = cancel
  return true;
}

function onPortsChanged() {
  if (pendingCallback && preselected !== undefined && (preselected === null || ports.some((p) => matches(p, preselected)))) {
    select(preselected);
    return;
  }
  mainWindow.webContents.send('serial-ports', ports);
}

session.defaultSession.on('select-serial-port', (event, portList, _webContents, callback) => {
  event.preventDefault();
  ports = portList;
  pendingCallback = callback;
  onPortsChanged();
});
session.defaultSession.on('serial-port-added', (_event, port) => {
  ports = [...ports.filter((p) => p.portId !== port.portId), port];
  onPortsChanged();
});
session.defaultSession.on('serial-port-removed', (_event, port) => {
  ports = ports.filter((p) => p.portId !== port.portId);
  onPortsChanged();
});
// Allow getPorts() to return the ports already granted
session.defaultSession.setDevicePermissionHandler((details) => details.deviceType === 'serial');

ipcMain.handle('serial-select', (_event, portIdOrName: string | null) => select(portIdOrName));

// Preload script
contextBridge.exposeInMainWorld('BluetoothSerialPortChooser', {
  onPorts: (callback) => {
    const listener = (_e, ports) => callback(ports);
    ipcRenderer.on('serial-ports', listener);
    return () => ipcRenderer.removeListener('serial-ports', listener);
  },
  select: (portIdOrName) => ipcRenderer.invoke('serial-select', portIdOrName),
});
```

Notes:

- Web Serial over Bluetooth may need the Chromium feature `EnableBluetoothSerialPortProfileInSerialApi`
  (`app.commandLine.appendSwitch('enable-features', 'EnableBluetoothSerialPortProfileInSerialApi')`).
- `navigator.serial.requestPort()` requires a **user gesture** (e.g. a click), so `scan()` and the first `connect()`
  to a device must follow a user action. To reconnect a known device without any user gesture (e.g. at startup),
  the host can grant a user activation first, from the main process:
  `await webContents.executeJavaScript('void 0', true /* userGesture */)`.
- `scan()` rejects if the request fails for another reason than a cancellation (e.g. `SecurityError`).

Without a chooser (e.g. in a browser), `scan()` and `connect()` open the browser native picker (user gesture required),
and `scan()` returns the ports granted to the page. Their MAC address is not exposed: the device `address`
(`web-serial-<index>`) depends on the order of the granted ports, and may change after a page reload.

## API Documentation

Interface and type definitions can be found [here](./src/definitions.ts).

# API

## Methods

- [BluetoothSerial.isEnabled](#isEnabled)
- [BluetoothSerial.canEnable](#canEnable)
- [BluetoothSerial.enable](#enable)
- [BluetoothSerial.disable](#disable)
- [BluetoothSerial.startEnabledNotifications](#startEnabledNotifications)
- [BluetoothSerial.stopEnabledNotifications](#stopEnabledNotifications)
- [BluetoothSerial.scan](#scan)
- [BluetoothSerial.connect](#connect)
- [BluetoothSerial.connectInsecure](#connectInsecure)
- [BluetoothSerial.disconnect](#disconnect)
- [BluetoothSerial.isConnected](#isConnected)
- [BluetoothSerial.read](#read)
- [BluetoothSerial.readUntil](#readUntil)
- [BluetoothSerial.startNotifications](#startNotifications)
- [BluetoothSerial.stopNotifications](#stopNotifications)
- [BluetoothSerial.write](#write)

## isEnabled

Reports if bluetooth is enabled.

  `isEnabled(): Promise<BluetoothState>;`

### Description

Function `isEnabled` calls the success whatever bluetooth is enabled or not. The promise will contain an attribute `enabled` indicating if bluetooth is enabled or *not* enabled. The failure callback will be called only if an error occurs.

If you want to enable bluetooth afterwards, you can use #enable directly, once #enable also check if the bluetooth is conected or not.

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .isEnabled()
  .then((response: BluetoothState) => {
    const status = response.enabled ? 'enabled' : 'disabled';
    console.log(`Bluetooth is ${status}`);
  })
  .catch(() => {
    console.log('Error checking bluetooth status');
  });
```

## canEnable

Reports if bluetooth can be enabled.

`canEnable(): Promise<BluetoothState>;`

### Description

Function `canEnable` calls the success whatever bluetooth can be enabled or not. The promise will contain an attribute `enabled` indicating if bluetooth can be enabled or *not*. The failure callback will be called only if an error occurs.

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .canEnable()
  .then((response: BluetoothState) => {
    const canEnable = response.enabled;
    console.log(`Bluetooth can be enabled ? ${canEnable}`);
  })
  .catch(() => {
    console.log('Error checking if bluetooth can be enabled');
  });
```

## enable

  Enable bluetooth if it is not enabled. Also request permissions for bluetooth access if it is necessary.

  `enable(): Promise<BluetoothState>;`

### Description

Function `enable` calls the success whatever bluetooth is successfully enabled or not. The promise will contain an attribute `enabled` indicating if bluetooth is enabled or *not* enabled after the process. The failure callback will be called only if an error occurs.

If the app does not have permission to use bluetooth, it will request it.

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .enable()
  .then((response: BluetoothState) => {
    const status = response.enabled ? 'enabled' : 'disabled';
    console.log(`Bluetooth is ${status}`);
  })
  .catch(() => {
    console.log('Error enabling bluetooth');
  });
```


## disable

Disable bluetooth if enabled. Also request permissions for bluetooth access if it is necessary.

`disable(): Promise<BluetoothState>;`

### Description

Function `disable` calls the success whatever bluetooth is successfully disabled or not. 
The promise will contain an attribute `enabled` indicating if bluetooth is enabled or *not* enabled after the process.
The failure callback will be called only if an error occurs.

If the app does not have permission to use bluetooth, it will request it.

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .disable()
  .then((response: BluetoothState) => {
    const status = response.enabled ? 'enabled' : 'disabled';
    console.log(`Bluetooth is ${status}`);
  })
  .catch(() => {
    console.log('Error disabling bluetooth');
  });
```


## startEnabledNotifications

Be notified when bluetooth status changed.

`startEnabledNotifications(): Promise<void>`;

### Description

Function `startEnabledNotifications` enable status notifications. In order to retrieve the values, use an Event Listener with 'onEnabledChanged' as event name.

``` typescript
const eventListener = BluetoothSerial.addListener('onEnabledChanged' , (response: BluetoothState) => {

    const { enabled } = response;
    //Do something with enabled variable
});
```

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .startEnabledNotifications()
  .then(() => {
      eventListener = BluetoothSerial.addListener('onEnabledChanged', (data: BluetoothState) => {
        console.log('Bluetooth state changed to ' + (data.enabled ? 'Enabled' : 'Disabled'));
      });
  })
  .catch(() => {
    console.log('Error starting enabled listener');
  });
```


## stopEnabledNotifications

Stops the propagation of value changes.

`stopEnabledNotifications(): Promise<void>`;

### Description

Function `stopEnabledNotifications` disable bluetooth state notifications. Additionally, the event listener has to be removed.

```typescript
eventListener.remove();
```

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .stopEnabledNotifications()
  .then(() => {
      eventListener.remove();
  })
  .catch(() => {
    console.log('Error disabling listener for device');
  });
```


## scan

Discover devices visible and close to the device

  `scan(): Promise<BluetoothScanResult>;`

### Description

#### Android

Function `scan` discovers Bluetooth devices close to the device and visible. The success callback is called with a list of objects similar to `list`, or an empty list if no devices are found.

Example list passed to success callback.

```json
[{
    "class": 0,
    "id": "00:11:22:33:44:55",
    "address": "00:11:22:33:44:55",
    "name": "Device 1"
}, {
    "class": 7936,
    "id": "01:23:6645:4D67:89:00",
    "address": "01:23:6645:4D67:89:00",
    "name": "Device 2"
}]
```

The discovery process takes a while to happen.
You may want to show a progress indicator while waiting for the discover proces to finish, and the sucess callback to be invoked.

Calling `connect` on an unpaired Bluetooth device should begin the Android pairing process.

### Parameters

None.

### Quick Example

```typescript
BluetoothSerial
  .scan()
  .then((result: BluetoothScanResult) => {
    result.devices.forEach((device: BluetoothDevice) {
        console.log(device.id);
    });
  })
  .catch(() => {
    console.log('Error scanning devices');
  });
```

## connect

Connect to a Bluetooth device.

  `connect(options: BluetoothConnectOptions): Promise<void>`;

### Description

Function `connect` connects to a Bluetooth device.  The callback Success will be called when the connection is successful.  Failure is called if the connection fails.

#### Android
For Android, `connect` takes a MAC address of the remote device.

### Parameters

- { __address__ }: Identifier of the remote device.

### Quick Example

```typescript
BluetoothSerial
  .connect({
    address: '00:11:22:33:44:55',
  })
  .then(() => {
    console.log('Successfully connected')
  })
  .catch(() => {
    console.log('Error connecting...');
  });
```

## connectInsecure

Connect insecurely to a Bluetooth device.

  `connectInsecure(options: BluetoothConnectOptions): Promise<void>`;

### Description

Function `connectInsecure` connects to a Bluetooth device.  The callback Success will be called when the connection is successful.  Failure is called if the connection fails.
Function `connectInsecure` works like [BluetoothSerial.connect](#connect), but creates an insecure connection to a Bluetooth device. See the [Android docs](https://developer.android.com/reference/android/bluetooth/BluetoothDevice.html#createInsecureRfcommSocketToServiceRecord(java.util.UUID)) for more information.

#### Android
For Android, `connectInsecure` takes a MAC address of the remote device.

### Parameters

- { __address__ }: Identifier of the remote device.

### Quick Example

```typescript
BluetoothSerial
  .connectInsecure({
    address: '00:11:22:33:44:55',
  })
  .then(() => {
    console.log('Successfully connected')
  })
  .catch(() => {
    console.log('Error connecting...');
  });
```

## disconnect

Disconnect a Bluetooth device.

  `disconnect(options: BluetoothConnectOptions): Promise<void>`;

### Description

Function `disconnect` disconnects a Bluetooth device.  The callback Success will be called when the disconnection is successful.  Failure is called if the disconnection fails.

#### Android
For Android, `disconnect` takes a MAC address of the remote device.

**Warning**: If no address is passed, all devices will be disconnected.

### Parameters

- { __address__ }: Identifier of the remote device.

### Quick Example

```typescript
BluetoothSerial
  .disconnect({
    address: '00:11:22:33:44:55',
  })
  .then(() => {
    console.log('Successfully disconnected')
  })
  .catch(() => {
    console.log('Error disconnecting...');
  });
```

## isConnected

Reports the connection status.

  `isConnected(options: BluetoothConnectOptions): Promise<BluetoothConnectResult>`;

### Description

Function `isConnected` calls the success callback with the connection status (connected or not connected). Failure will be called only if an error occurs.

#### Android
For Android, `isConnected` takes a MAC address of the remote device.

### Parameters

- { __address__ }: Identifier of the remote device.

### Quick Example

```typescript
BluetoothSerial
  .isConnected({
    address: '00:11:22:33:44:55',
  })
  .then((result: BluetoothConnectResult) => {
    const status = result.connected ? 'connected' : 'disconnected';
    console.log(`Device is ${status}`);
  })
  .catch(() => {
    console.log('Error checking connection status');
  });
```

## read

Reads data from the buffer.

  `read(options: BluetoothReadOptions): Promise<BluetoothReadResult>`;

### Description

Function `read` reads the data from the buffer. The data is passed to the success callback as a String.  Calling `read` when no data is available will pass an empty String to the callback.

### Parameters

- { __address__ }: Identifier of the remote device.

### Quick Example

```typescript
BluetoothSerial
  .read({
    address: '00:11:22:33:44:55',
  })
  .then((result: BluetoothReadResult) => {
    console.log(result.data);
  })
  .catch(() => {
    console.log('Error reading data from device');
  });
```

## readUntil

Reads data from the buffer until it reaches a delimiter.

  `readUntil(options: BluetoothReadUntilOptions): Promise<BluetoothReadResult>`;

### Description

Function `readUntil` reads the data from the buffer until it reaches a delimiter.  The data is passed to the success callback as a String.  If the buffer does not contain the delimiter, an empty String is passed to the callback.

### Parameters

- { __address__ }: Identifier of the remote device.
- { __delimiter__ }: Delimiter.

### Quick Example

```typescript
BluetoothSerial
  .readUntil({
    address: '00:11:22:33:44:55',
    delimiter: '\n',
  })
  .then((result: BluetoothReadResult) => {
    console.log(result.data);
  })
  .catch(() => {
    console.log('Error reading data from device');
  });
```

## startNotifications

Enable and be notified when any data is received.

  `startNotifications(options: BluetoothEnableNotificationsOptions): Promise<void>`;

### Description

Function `startNotifications` enable notifications. In order to retrieve the values, use an Event Listener with 'onRead' as event name.

``` typescript
const eventListener = BluetoothSerial.addListener('onRead' , (response: BluetoothReadResult) => {

    const { value } = response;
    //Do something with the value
});
```

### Parameters

- { __address__ }: Identifier of the remote device.
- { __delimiter__ }: Delimiter for notification.

### Quick Example

```typescript
BluetoothSerial
  .startNotifications({
    address: '00:11:22:33:44:55',
    delimiter: '\n',
  })
  .then((result: BluetoothEnableNotificationsResult) => {
      eventListener = BluetoothSerial.addListener('onRead', (data: BluetoothReadResult) => {
      console.log("Received value: " + data.value);
    });
  })
  .catch(() => {
    console.log('Error enabling listener for device');
  });
```

## stopNotifications

Stops the propagation of value changes.

  `stopNotifications(options: BluetoothDisableNotificationsOptions): Promise<void>`;

### Description

Function `stopNotifications` disable notifications. Additionally, the event listener has to be removed.

```typescript
eventListener.remove();
```

### Parameters

- { __address__ }: Identifier of the remote device.

### Quick Example

```typescript
BluetoothSerial
  .stopNotifications({
    address: '00:11:22:33:44:55',
  })
  .then(() => {
    eventListener.remove();
  })
  .catch(() => {
    console.log('Error disabling listener for device');
  });
```

## write

Write data to the buffer.

  `write(options: BluetoothWriteOptions): Promise<void>`;

### Description

Function `write` writes data to the buffer.

### Parameters

- { __address__ }: Identifier of the remote device.
- { __value__ }: String to send (UTF-8 encoded), or array of bytes (integers from 0 to 255) (since 6.1.2).

### Quick Example

```typescript
BluetoothSerial
  .write({
    address: '00:11:22:33:44:55',
    value: 'Hello world',
  })
  .then(() => {
    console.log('Value sent to device');
  })
  .catch(() => {
    console.log('Error writing data to device');
  });
```

```typescript
// Send raw bytes
await BluetoothSerial.write({
  address: '00:11:22:33:44:55',
  value: [0x02, 0x10, 0xff],
});
```
