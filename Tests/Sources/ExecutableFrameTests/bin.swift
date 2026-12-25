import TestFlows

@main
enum ExecutableFrameTestCLI {
    static func main() async {
        await TestFlowCLI.run(ExecutableFrameTests.suite)
    }
}
