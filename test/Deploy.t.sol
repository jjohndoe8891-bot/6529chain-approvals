// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.37;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {Approvals} from "../src/Approvals.sol";
import {TestWallet} from "./utils/Wallets.sol";

/// @dev The script with another build standing in for this one: the init code gains one byte, as
/// a change of source, setting or compiler would change it.
contract DeployAnotherBuild is Deploy {
    function initCode() public pure override returns (bytes memory) {
        return bytes.concat(type(Approvals).creationCode, hex"00");
    }
}

/// @dev The script with an init code shorter than the reviewed runtime.
contract DeployShortBuild is Deploy {
    function initCode() public pure override returns (bytes memory) {
        return hex"00";
    }
}

/// @dev Opens two internal checks that `deploy` and `check` reach with matching values only.
contract DeployChecks is Deploy {
    function layout(string memory json) external view returns (uint256 start, uint256 length) {
        return _layout(json);
    }

    function checkDeployed(address deployment, bytes32 codeHash) external view {
        _checkDeployed(deployment, codeHash);
    }
}

/// @dev The deployment script against a CREATE2 deployer with its canonical code: the checks
/// before broadcast, the prediction of the address and the code hash, the checks after deploying,
/// and re-runs.
contract DeployTest is Test {
    /// @dev The deterministic deployment proxy's runtime code, as Ethereum mainnet and Sepolia
    /// hold it at 0x4e59b44847b379578588920cA78FbF26c0B4956C.
    bytes internal constant CREATE2_DEPLOYER_CODE =
        hex"7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe03601600081602082378035828234f58015156039578182fd5b8082525050506014600cf3";

    /// @dev The salt name docs/deploying.md documents, and the init code hash, address and code
    /// hash the current build gets with it. A change to the build moves them, and this test fails
    /// until these constants are updated. It checks only its own constants: tools/check_addresses.py
    /// checks the copies in the documents, and `tools/make_tx_builder.py --check` the Transaction
    /// Builder files.
    bytes32 internal constant SALT_DOCUMENTED = keccak256("6529chain.approvals.v2");
    bytes32 internal constant INIT_CODE_HASH_DOCUMENTED =
        0xf81ecdb48876b1afcca4bce265f38eef2cb745e4e61d3b9d724de5be28b13412;
    address internal constant ADDRESS_DOCUMENTED = 0x702B2E9c58AA099b57B3EfE08E369DeFf33aBEE2;
    bytes32 internal constant CODE_HASH_DOCUMENTED = 0x44c221858c8e0e28bf72f1fe471482234410fc5f5833eb6b0c28dc07ae165f39;

    Deploy internal script;
    bytes32 internal constant SALT = keccak256("salt");

    function setUp() public {
        script = new Deploy();
        vm.etch(script.CREATE2_DEPLOYER(), CREATE2_DEPLOYER_CODE);
    }

    function _snapshot() internal view returns (string memory) {
        return vm.readFile("test/snapshots/Approvals.code.json");
    }

    /// Every approved value given, as a deployment requires.
    function _approved(bytes32 salt) internal view returns (Deploy.Params memory) {
        return Deploy.Params({
            salt: salt,
            chainId: block.chainid,
            expectedAddress: script.predict(salt),
            expectedInitCodeHash: script.initCodeHash()
        });
    }

    /// The code the test etches is the code the script expects.
    function test_DeployerCodeIsTheCanonicalOne() public view {
        assertEq(keccak256(CREATE2_DEPLOYER_CODE), script.CREATE2_DEPLOYER_CODEHASH());
        assertEq(script.CREATE2_DEPLOYER().codehash, script.CREATE2_DEPLOYER_CODEHASH());
    }

    function test_DeploysAtThePredictedAddress() public {
        Deploy.Params memory p = _approved(SALT);
        Approvals approvals = script.deploy(p);
        assertEq(address(approvals), p.expectedAddress);
        assertEq(
            address(approvals),
            vm.computeCreate2Address(SALT, keccak256(type(Approvals).creationCode), script.CREATE2_DEPLOYER())
        );
        assertEq(address(approvals).codehash, script.predictCodeHash(SALT));
    }

    /// The deployed code is the snapshot's runtime with the contract's own address at the
    /// immutable's place, checked here independently of the script.
    function test_DeployedCodeMatchesTheSnapshot() public {
        Approvals approvals = script.deploy(_approved(SALT));
        string memory json = _snapshot();
        bytes memory code = address(approvals).code;
        uint256 start = vm.parseJsonUint(json, ".immutableSelf[0].start");
        assertEq(start, 489);
        assertEq(vm.parseJsonUint(json, ".immutableSelf[0].length"), 32);
        assertEq(code.length, vm.parseJsonUint(json, ".runtimeLength"));
        bytes32 self;
        assembly ("memory-safe") {
            self := mload(add(add(code, 32), start))
        }
        assertEq(self, bytes32(uint256(uint160(address(approvals)))));
        for (uint256 i = 0; i < 32; i++) {
            code[start + i] = 0;
        }
        assertEq(keccak256(code), vm.parseJsonBytes32(json, ".runtimeHashWithSelfZeroed"));
        assertEq(script.initCodeHash(), vm.parseJsonBytes32(json, ".initCodeHash"));
    }

    /// The contract deployed through the script works: its own address is the one it was
    /// deployed at, so a wallet's plain call records and a delegatecall is refused.
    function test_DeployedContractRecordsAndRefusesDelegatecall() public {
        Approvals approvals = script.deploy(_approved(SALT));
        TestWallet wallet = new TestWallet();
        bytes memory data = abi.encodeCall(Approvals.approveProposal, (bytes32(uint256(1)), bytes32(uint256(2))));
        wallet.exec(address(approvals), data);
        bytes32 changeId = keccak256(bytes.concat(bytes1(uint8(3)), bytes32(uint256(2))));
        assertEq(approvals.approved(address(wallet), bytes32(uint256(1)), changeId), block.number);
        vm.expectRevert(Approvals.DelegateCallRefused.selector);
        wallet.execDelegate(address(approvals), data);
    }

    /// The prediction holds for any salt, and the deployed code hash is the predicted one. Each
    /// run deploys, so the run counts are lower than the repository's defaults.
    /// forge-config: default.fuzz.runs = 1000
    /// forge-config: deep.fuzz.runs = 10000
    function testFuzz_PredictionHolds(bytes32 salt) public {
        vm.assume(salt != bytes32(0));
        address predicted = script.predict(salt);
        assertEq(predicted, vm.computeCreate2Address(salt, script.initCodeHash(), script.CREATE2_DEPLOYER()));
        bytes32 codeHash = script.predictCodeHash(salt);
        Approvals approvals = script.deploy(_approved(salt));
        assertEq(address(approvals), predicted);
        assertEq(address(approvals).codehash, codeHash);
    }

    /// The documented salt gives the documented values with this build.
    function test_DocumentedSaltGivesTheDocumentedValues() public view {
        assertEq(SALT_DOCUMENTED, 0x66761a969285b0fe364b1b24a5abae9786a167a47ef141167c8f774b183b98a0);
        assertEq(script.initCodeHash(), INIT_CODE_HASH_DOCUMENTED);
        assertEq(script.predict(SALT_DOCUMENTED), ADDRESS_DOCUMENTED);
        assertEq(script.predictCodeHash(SALT_DOCUMENTED), CODE_HASH_DOCUMENTED);
    }

    function test_DeployDataIsTheSaltThenTheInitCode() public view {
        assertEq(script.deployData(SALT), bytes.concat(SALT, type(Approvals).creationCode));
    }

    /// A deployment names each missing approval before anything is broadcast.
    function test_RequiresEveryApproval() public {
        Deploy.Params memory p = _approved(SALT);
        p.salt = bytes32(0);
        vm.expectRevert(abi.encodeWithSelector(Deploy.MissingApproval.selector, "APPROVALS_SALT"));
        script.deploy(p);

        p = _approved(SALT);
        p.chainId = 0;
        vm.expectRevert(abi.encodeWithSelector(Deploy.MissingApproval.selector, "APPROVALS_CHAIN_ID"));
        script.deploy(p);

        p = _approved(SALT);
        p.expectedAddress = address(0);
        vm.expectRevert(abi.encodeWithSelector(Deploy.MissingApproval.selector, "APPROVALS_EXPECTED_ADDRESS"));
        script.deploy(p);

        p = _approved(SALT);
        p.expectedInitCodeHash = bytes32(0);
        vm.expectRevert(abi.encodeWithSelector(Deploy.MissingApproval.selector, "APPROVALS_EXPECTED_INIT_CODE_HASH"));
        script.deploy(p);
    }

    function test_RefusesTheWrongChain() public {
        Deploy.Params memory p = _approved(SALT);
        p.chainId = 1;
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, uint256(1), block.chainid));
        script.deploy(p);

        // An approval for Sepolia does not hold on mainnet.
        p.chainId = 11_155_111;
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, uint256(11_155_111), uint256(1)));
        script.deploy(p);
    }

    function test_RefusesAnotherExpectedAddress() public {
        Deploy.Params memory p = _approved(SALT);
        address predicted = p.expectedAddress;
        p.expectedAddress = address(0x6529);
        vm.expectRevert(abi.encodeWithSelector(Deploy.PredictionMismatch.selector, address(0x6529), predicted));
        script.deploy(p);

        // The address another salt predicts is refused too.
        p.expectedAddress = script.predict(keccak256("another salt"));
        vm.expectRevert(abi.encodeWithSelector(Deploy.PredictionMismatch.selector, p.expectedAddress, predicted));
        script.deploy(p);
    }

    function test_RefusesAnotherInitCodeHash() public {
        Deploy.Params memory p = _approved(SALT);
        p.expectedInitCodeHash = keccak256("another build");
        vm.expectRevert(
            abi.encodeWithSelector(Deploy.InitCodeMismatch.selector, keccak256("another build"), script.initCodeHash())
        );
        script.deploy(p);
    }

    /// A build that differs from test/snapshots/Approvals.code.json stops the run, even when the
    /// operator approved that build's hash.
    function test_RefusesABuildTheSnapshotDoesNotRecord() public {
        DeployAnotherBuild other = new DeployAnotherBuild();
        Deploy.Params memory p = Deploy.Params({
            salt: SALT,
            chainId: block.chainid,
            expectedAddress: other.predict(SALT),
            expectedInitCodeHash: other.initCodeHash()
        });
        vm.expectRevert(
            abi.encodeWithSelector(
                Deploy.BuildNotTheReviewedOne.selector,
                vm.parseJsonBytes32(_snapshot(), ".initCodeHash"),
                other.initCodeHash()
            )
        );
        other.deploy(p);

        // Its runtime cannot be predicted either: the end of its init code is not the reviewed runtime.
        vm.expectPartialRevert(Deploy.RuntimeNotInInitCode.selector);
        other.predictCodeHash(SALT);
    }

    function test_RefusesMissingDeployerCode() public {
        Deploy.Params memory p = _approved(SALT);
        vm.etch(script.CREATE2_DEPLOYER(), "");
        vm.expectRevert(abi.encodeWithSelector(Deploy.DeployerHasNoCode.selector, script.CREATE2_DEPLOYER()));
        script.deploy(p);
    }

    function test_RefusesOtherDeployerCode() public {
        Deploy.Params memory p = _approved(SALT);
        vm.etch(script.CREATE2_DEPLOYER(), hex"00");
        vm.expectRevert(abi.encodeWithSelector(Deploy.DeployerCodeMismatch.selector, keccak256(hex"00")));
        script.deploy(p);
    }

    function test_RerunReturnsTheExistingDeployment() public {
        Approvals first = script.deploy(_approved(SALT));
        Approvals second = script.deploy(_approved(SALT));
        assertEq(address(first), address(second));
    }

    /// Other code at the predicted address stops a re-run, and so does the reviewed runtime
    /// carrying another address at the immutable's place.
    function test_RerunRefusesOtherCodeAtTheAddress() public {
        Deploy.Params memory p = _approved(SALT);
        vm.etch(p.expectedAddress, hex"00");
        vm.expectRevert(
            abi.encodeWithSelector(Deploy.RuntimeNotTheReviewedOne.selector, p.expectedAddress, keccak256(hex"00"))
        );
        script.deploy(p);

        bytes memory elsewhere = address(new Approvals()).code;
        vm.etch(p.expectedAddress, elsewhere);
        vm.expectRevert(
            abi.encodeWithSelector(Deploy.RuntimeNotTheReviewedOne.selector, p.expectedAddress, keccak256(elsewhere))
        );
        script.deploy(p);
    }

    /// The reviewed runtime with its own address in place and one other byte changed.
    function test_RerunRefusesOneOtherByteInTheRuntime() public {
        Deploy.Params memory p = _approved(SALT);
        bytes memory code = address(script.deploy(p)).code;
        code[code.length - 1] ^= 0x01;
        vm.etch(p.expectedAddress, code);
        vm.expectRevert(
            abi.encodeWithSelector(Deploy.RuntimeNotTheReviewedOne.selector, p.expectedAddress, keccak256(code))
        );
        script.deploy(p);
    }

    /// CREATE2 fails at an address with a nonce, so the deployer returns no address. The failed
    /// CREATE2 uses up the gas it is given, so the call has a limit.
    function test_StopsWhenTheDeployerCreatesNothing() public {
        Deploy.Params memory p = _approved(SALT);
        vm.setNonce(p.expectedAddress, 1);
        vm.expectRevert(abi.encodeWithSelector(Deploy.DeploymentFailed.selector, p.expectedAddress, address(0)));
        script.deploy{gas: 30_000_000}(p);
    }

    function test_RefusesAnInitCodeShorterThanTheRuntime() public {
        DeployShortBuild short = new DeployShortBuild();
        bytes32 reviewed = vm.parseJsonBytes32(_snapshot(), ".runtimeHashWithSelfZeroed");
        vm.expectRevert(abi.encodeWithSelector(Deploy.RuntimeNotInInitCode.selector, reviewed, bytes32(0)));
        short.predictCodeHash(SALT);
    }

    function test_RefusesAnotherPredictedCodeHash() public {
        DeployChecks checks = new DeployChecks();
        address deployment = address(script.deploy(_approved(SALT)));
        checks.checkDeployed(deployment, deployment.codehash);

        bytes32 other = keccak256("another code hash");
        vm.expectRevert(
            abi.encodeWithSelector(Deploy.CodeHashMismatch.selector, deployment, other, deployment.codehash)
        );
        checks.checkDeployed(deployment, other);
    }

    /// The script knows one immutable of 32 bytes inside the runtime, and stops on any other layout.
    function test_RefusesAnotherSnapshotLayout() public {
        DeployChecks checks = new DeployChecks();
        (uint256 start, uint256 length) =
            checks.layout('{"immutableSelf":[{"start":68,"length":32}],"runtimeLength":100}');
        assertEq(start, 68);
        assertEq(length, 100);

        vm.expectRevert(abi.encodeWithSelector(Deploy.SnapshotHasOtherLayout.selector, "immutableSelf"));
        checks.layout('{"immutableSelf":[{"start":4,"length":32},{"start":68,"length":32}],"runtimeLength":100}');

        vm.expectRevert(abi.encodeWithSelector(Deploy.SnapshotHasOtherLayout.selector, "immutableSelf[0].length"));
        checks.layout('{"immutableSelf":[{"start":68,"length":20}],"runtimeLength":100}');

        vm.expectRevert(abi.encodeWithSelector(Deploy.SnapshotHasOtherLayout.selector, "immutableSelf[0].start"));
        checks.layout('{"immutableSelf":[{"start":69,"length":32}],"runtimeLength":100}');
    }

    function test_CheckReadsTheDeployment() public {
        vm.expectRevert(abi.encodeWithSelector(Deploy.NotDeployed.selector, script.predict(SALT)));
        script.check(SALT);

        Approvals approvals = script.deploy(_approved(SALT));
        (address deployment, bytes32 codeHash) = script.check(SALT);
        assertEq(deployment, address(approvals));
        assertEq(codeHash, address(approvals).codehash);
    }

    /// The only test that touches the environment: variables are shared by tests running in
    /// parallel.
    function test_RunReadsTheEnvironment() public {
        vm.setEnv("APPROVALS_SALT", vm.toString(SALT_DOCUMENTED));
        vm.setEnv("APPROVALS_CHAIN_ID", vm.toString(block.chainid));
        vm.setEnv("APPROVALS_EXPECTED_ADDRESS", vm.toString(ADDRESS_DOCUMENTED));
        vm.setEnv("APPROVALS_EXPECTED_INIT_CODE_HASH", vm.toString(vm.parseJsonBytes32(_snapshot(), ".initCodeHash")));
        Approvals approvals = script.run();
        assertEq(address(approvals), ADDRESS_DOCUMENTED);
        assertEq(address(approvals).codehash, CODE_HASH_DOCUMENTED);
    }
}
