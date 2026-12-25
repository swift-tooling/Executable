import TestFlows

@main
enum ExecutableTestCLI {
    static func main() async {
        await TestFlowCLI.run(ExecutableTestSuite.suite)
    }
}
