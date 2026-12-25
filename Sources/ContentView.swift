import SwiftUI
import CoreBluetooth

class FlipperBLEBridge: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var status = "Buscando Flipper Zero..."
    @Published var lastQuery = ""
    @Published var lastResponse = ""
    
    private var centralManager: CBCentralManager!
    private var flipperPeripheral: CBPeripheral?
    private var rxCharacteristic: CBCharacteristic?
    
    private let nusServiceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private let nusRxCharUUID  = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private let nusTxCharUUID  = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    
    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }
    
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            status = "Escaneando Flipper Zero..."
            centralManager.scanForPeripherals(withServices: nil, options: nil)
        } else {
            status = "Activa el Bluetooth del iPhone"
        }
    }
    
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        if let name = peripheral.name, name.contains("Flipper") {
            status = "Conectando a \(name)..."
            flipperPeripheral = peripheral
            flipperPeripheral?.delegate = self
            centralManager.stopScan()
            centralManager.connect(peripheral, options: nil)
        }
    }
    
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        status = "Conectado al Flipper Zero"
        peripheral.discoverServices([nusServiceUUID])
    }
    
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        status = "Desconectado. Buscando de nuevo..."
        centralManager.scanForPeripherals(withServices: nil, options: nil)
    }
    
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for service in services where service.uuid == nusServiceUUID {
            peripheral.discoverCharacteristics([nusRxCharUUID, nusTxCharUUID], for: service)
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        for char in chars {
            if char.uuid == nusRxCharUUID {
                rxCharacteristic = char
            } else if char.uuid == nusTxCharUUID {
                peripheral.setNotifyValue(true, for: char)
            }
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == nusTxCharUUID,
              let data = characteristic.value,
              let query = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !query.isEmpty else { return }
        
        DispatchQueue.main.async {
            self.lastQuery = query
            self.searchWebAndReply(query: query)
        }
    }
    
    private func searchWebAndReply(query: String) {
        let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let ddgUrl = URL(string: "https://duckduckgo.com") else { return }
        
        URLSession.shared.dataTask(with: ddgUrl) { data, _, _ in
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let abstract = json["AbstractText"] as? String,
               !abstract.isEmpty {
                let clean = self.sanitizeForFlipper(abstract)
                DispatchQueue.main.async {
                    self.lastResponse = clean
                    self.sendToFlipper(text: clean)
                }
            } else {
                self.fallbackWikipedia(query: query)
            }
        }.resume()
    }
    
    private func fallbackWikipedia(query: String) {
        let formatted = query.replacingOccurrences(of: " ", with: "_")
        let encoded = formatted.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard let wikiUrl = URL(string: "https://wikipedia.org") else { return }
        
        URLSession.shared.dataTask(with: wikiUrl) { data, _, _ in
            var replyText = "Sin resultados para: \(query)"
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let extract = json["extract"] as? String,
               !extract.isEmpty {
                replyText = self.sanitizeForFlipper(extract)
            }
            DispatchQueue.main.async {
                self.lastResponse = replyText
                self.sendToFlipper(text: replyText)
            }
        }.resume()
    }
    
    // Limpia tildes/caracteres especiales para que la fuente ASCII del Flipper los lea sin símbolos raros
    private func sanitizeForFlipper(_ text: String) -> String {
        let folded = text.folding(options: .diacriticInsensitive, locale: .current)
        return String(folded.prefix(480))
    }
    
    private func sendToFlipper(text: String) {
        guard let peripheral = flipperPeripheral, let rxChar = rxCharacteristic,
              let data = text.data(using: .utf8) else { return }
        
        let chunkSize = 20
        var offset = 0
        while offset < data.count {
            let length = min(chunkSize, data.count - offset)
            let chunk = data.subdata(in: offset..<(offset + length))
            peripheral.writeValue(chunk, for: rxChar, type: .withoutResponse)
            offset += length
            Thread.sleep(forTimeInterval: 0.02) // Pausa de 20ms para no saturar el buffer BLE del Flipper
        }
    }
}

struct ContentView: View {
    @StateObject private var bridge = FlipperBLEBridge()
    
    var body: some View {
        VStack(spacing: 16) {
            Text("Flipper Search Bridge").font(.title2).bold()
            Text(bridge.status).foregroundColor(.blue)
            Divider()
            Text("Consulta: \(bridge.lastQuery)").bold()
            ScrollView {
                Text(bridge.lastResponse)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
        .padding()
    }
}
