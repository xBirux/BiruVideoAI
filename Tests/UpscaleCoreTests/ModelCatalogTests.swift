import CoreML
import Testing
@testable import UpscaleCore

@Suite struct ModelCatalogTests {
    @Test func filesPerModelAndScale() {
        #expect(UpscaleModel.anime.file(forScale: 2) == ("AnimeCUGAN2x", 2))
        #expect(UpscaleModel.anime.file(forScale: 4) == ("AnimeCUGAN4x", 4))
        for scale in [2, 4] {
            #expect(UpscaleModel.animeSoft.file(forScale: scale) == ("AnimeV3", 4))
            #expect(UpscaleModel.generalLow.file(forScale: scale) == ("GeneralV3Low", 4))
            #expect(UpscaleModel.generalMedium.file(forScale: scale) == ("GeneralV3Medium", 4))
            #expect(UpscaleModel.generalHigh.file(forScale: scale) == ("GeneralV3High", 4))
        }
    }

    @Test func allModelFilesListsEveryDistinctFileOnce() throws {
        #expect(UpscaleModel.allModelFiles
            == ["AnimeCUGAN2x", "AnimeCUGAN4x", "AnimeV3", "GeneralV3Low", "GeneralV3Medium", "GeneralV3High"])
        for name in UpscaleModel.allModelFiles {
            let url = try ModelCatalog.url(fileName: name)
            #expect(url.lastPathComponent == name + ".mlmodelc")
        }
    }

    /// Settings that say "anime" now mean Real-CUGAN; AnimeV3 is "animeSoft".
    @Test func rawValues() {
        #expect(UpscaleModel(rawValue: "anime") == .anime)
        #expect(UpscaleModel(rawValue: "anime")?.file(forScale: 2).fileName == "AnimeCUGAN2x")
        #expect(UpscaleModel(rawValue: UpscaleModel.animeSoft.rawValue) == .animeSoft)
        #expect(UpscaleModel.allCases == [.anime, .animeSoft, .generalLow, .generalMedium, .generalHigh])
    }

    @Test func unknownFileIsNotFound() {
        #expect(throws: ModelCatalogError.self) { try ModelCatalog.url(fileName: "NoSuchModel") }
    }

    /// Loading checks the model's output shape against the expected native scale.
    @Test func loadRejectsWrongNativeScale() throws {
        let cugan = try CoreMLUpscaler.loadModel(fileName: "AnimeCUGAN2x", nativeScale: 2,
                                                 computeUnits: .cpuAndNeuralEngine)
        #expect(cugan.modelDescription.outputDescriptionsByName["output"] != nil)
        #expect(throws: UpscalerError.self) {
            try CoreMLUpscaler.loadModel(fileName: "AnimeV3", nativeScale: 2, computeUnits: .cpuAndNeuralEngine)
        }
        #expect(throws: UpscalerError.self) {
            try CoreMLUpscaler.loadModel(fileName: "AnimeCUGAN2x", nativeScale: 4, computeUnits: .cpuAndNeuralEngine)
        }
    }
}
