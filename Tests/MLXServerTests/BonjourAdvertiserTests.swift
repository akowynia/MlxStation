import Testing
import Foundation
import MLXServer

@Suite("Bonjour Advertiser Security Tests")
struct BonjourAdvertiserTests {

    @Test func testBonjourAdvertisingGatingRequiresExposeAndAuthValidator() async {
        let localOnly = SecurityConfiguration(
            requireAuthOnLocalhost: false,
            exposeToNetwork: false,
            tokenValidator: { _ in .admin }
        )
        #expect(BonjourAdvertiser.shouldAdvertise(securityConfiguration: localOnly) == false)

        let exposedWithoutValidator = SecurityConfiguration(
            requireAuthOnLocalhost: false,
            exposeToNetwork: true,
            tokenValidator: nil
        )
        #expect(BonjourAdvertiser.shouldAdvertise(securityConfiguration: exposedWithoutValidator) == false)

        let exposedWithAuth = SecurityConfiguration(
            requireAuthOnLocalhost: true,
            exposeToNetwork: true,
            tokenValidator: { _ in .inference }
        )
        #expect(BonjourAdvertiser.shouldAdvertise(securityConfiguration: exposedWithAuth) == true)

        let advertiser = BonjourAdvertiser()
        let startedWhenLocal = await advertiser.start(port: 11434, securityConfiguration: localOnly)
        #expect(startedWhenLocal == false)
        #expect(await advertiser.isAdvertising == false)
    }

    @Test func testTXTRecordContainsOnlySafeMetadata() {
        let txt = BonjourAdvertiser.buildTXTRecordDictionary(port: 11434)
        #expect(Set(txt.keys) == ["api_version", "protocols", "port"])
        #expect(txt["api_version"] == "1")
        #expect(txt["protocols"]?.contains("openai") == true)
        #expect(txt["protocols"]?.contains("anthropic") == true)
        #expect(txt["protocols"]?.contains("ollama") == true)
        #expect(txt["port"] == "11434")

        for (k, v) in txt {
            #expect(!k.lowercased().contains("key"))
            #expect(!k.lowercased().contains("token"))
            #expect(!v.contains("/Users/"))
        }
    }
}
