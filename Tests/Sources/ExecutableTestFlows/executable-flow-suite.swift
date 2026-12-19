import TestFlows

enum ExecutableFlowSuite: TestFlowRegistry {
    static let title = "Executable flow tests"

    static let flows: [TestFlow] = [
        targetsFlow,
        productsFlow,
        packageIntrospectionFlow,
        packageGraphFlow,
        packageSourceInventoryFlow,
        resolveFlow,
        buildLibraryFlow,
        processEvaluatorFlow,
        swiftPMProcessesFlow,
        objectRenewerFlow,
        buildFlow,
        buildWorkflowFlow,
        testDeclarationFlow,
        workflowPlanningFlow,
        workflowExecutionFlow,
        workflowPackageFlow,
        configurationDiscoveryFlow,
        packageFrameMigrationFlow,
        pklRenderingFlow,
        packageCommandFlow,
        commandFamilyFlow,
        versionCommandFlow,
        appCommandFlow,
        codeSigningFlow,
        signedDeploymentFlow,
        swiftRunFlow,
        publishFlow,
    ]
}
