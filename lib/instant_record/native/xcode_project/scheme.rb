require "cgi/escape"

module InstantRecord
  module Native
    class XcodeProject
      def scheme
        app = buildable(:app_target, "#{@name}.app", @name)
        <<~SCHEME
          <?xml version="1.0" encoding="UTF-8"?>
          <Scheme LastUpgradeVersion = "2720" version = "1.7">
             <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
                <BuildActionEntries>
                   <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
                      #{app}
                   </BuildActionEntry>
                </BuildActionEntries>
             </BuildAction>
             <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
                <Testables>
                   <TestableReference skipped = "NO">
                      #{buildable(:test_target, "#{@name}UITests.xctest", "#{@name}UITests")}
                   </TestableReference>
                </Testables>
             </TestAction>
             <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
                <BuildableProductRunnable runnableDebuggingMode = "0">
                   #{app}
                </BuildableProductRunnable>
             </LaunchAction>
          </Scheme>
        SCHEME
      end

      private

      def buildable(kind, product, target)
        %(<BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "#{id(kind)}" BuildableName = "#{CGI.escapeHTML(product)}" BlueprintName = "#{CGI.escapeHTML(target)}" ReferencedContainer = "container:#{CGI.escapeHTML(@name)}.xcodeproj">\n            </BuildableReference>)
      end
    end
  end
end
