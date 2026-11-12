import Foundation
import Testing
@testable import XcdevKit

/// ArgumentParser's zsh script offers an argument that may only follow `--` right after its command, so zsh completes
/// that argument, which offers nothing, and lists none of the options: `xcd run <Tab>` showed nothing.
@Suite struct ZshCompletionScriptTests {
    /// Three commands' functions as ArgumentParser 1.8.2 writes them, cut to their specs.
    static let script = """
    #compdef xcd

    _xcd_run() {
        local -ar arg_specs=(
            '--device[Device name from .xcdev.yml.]:device:{__xcd_custom_complete ---completion run -- --device}'
            '*:args:'
            '--json[Print one JSON object instead of text (also\\: XCD_OUTPUT=json).]'
        )
        _arguments -w -s -S : "${arg_specs[@]}" && ret=0
    }

    _xcd_lint() {
        local -ar arg_specs=(
            '*:paths:_files'
        )
        _arguments -w -s -S : "${arg_specs[@]}" && ret=0
    }

    _xcd_sim_location() {
        local -ar arg_specs=(
            '*:args:'
        )
        _arguments -w -s -S : "${arg_specs[@]}" && ret=0
    }

    """

    /// The command tree as `_dumpHelp()` gives it, cut to what the fix reads, with each positional argument's parsing.
    static func commands(run: String = "postTerminator", location: String = "default") -> String {
        """
        {"serializationVersion": 0, "command": {"commandName": "xcd", "subcommands": [
          {"commandName": "run", "superCommands": ["xcd"], "arguments": [
            {"kind": "option", "valueName": "device", "parsingStrategy": "default"},
            {"kind": "positional", "valueName": "args", "parsingStrategy": "\(run)"}]},
          {"commandName": "lint", "superCommands": ["xcd"], "arguments": [
            {"kind": "positional", "valueName": "paths", "parsingStrategy": "default"}]},
          {"commandName": "sim", "superCommands": ["xcd"], "subcommands": [
            {"commandName": "location", "superCommands": ["xcd", "sim"], "arguments": [
              {"kind": "positional", "valueName": "args", "parsingStrategy": "\(location)"}]}]}]}}
        """
    }

    /// The script with one line of one function left out.
    static func without(_ line: String, in function: String) -> String {
        let start = script.range(of: "\(function)() {\n")!.upperBound
        let found = script.range(of: "        \(line)\n", range: start..<script.endIndex)!
        return script.replacingCharacters(in: found, with: "")
    }

    @Test func anArgumentThatOnlyFollowsTheTerminatorIsLeftOutOfItsCommandsFunction() {
        let fixed = ZshCompletionScript.fixed(Self.script, commands: Self.commands())
        #expect(fixed == Self.without("'*:args:'", in: "_xcd_run"))
    }

    /// The function's name is the command's path; `sim location`'s `args` is the one that follows `--` here.
    @Test func aSubcommandsArgumentIsFoundByItsPath() {
        let commands = Self.commands(run: "default", location: "postTerminator")
        let fixed = ZshCompletionScript.fixed(Self.script, commands: commands)
        #expect(fixed == Self.without("'*:args:'", in: "_xcd_sim_location"))
    }

    @Test func argumentsThatNeedNoTerminatorStay() {
        #expect(ZshCompletionScript.fixed(Self.script, commands: Self.commands(run: "default")) == Self.script)
    }

    /// Another shell's script, or a command tree that can't be read, is printed as ArgumentParser wrote it.
    @Test(arguments: [("#!/bin/bash\n_xcd_run() {\n        '*:args:'\n}\n", commands()), (script, "{")])
    func anythingElseComesBackUnchanged(script: String, commands: String) {
        #expect(ZshCompletionScript.fixed(script, commands: commands) == script)
    }
}
