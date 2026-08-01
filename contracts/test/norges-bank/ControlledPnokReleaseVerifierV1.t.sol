// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {
    ControlledPnokReleasePublicValuesV1,
    ControlledPnokReleaseVerifierV1
} from "@norges-bank/ControlledPnokReleaseVerifierV1.sol";
import {IPnokReleaseVerifierV1} from "@norges-bank/WnokBridgeVaultV1.sol";
import {Test} from "forge-std/Test.sol";

contract VerifierCallingVault {
    function verify(IPnokReleaseVerifierV1 verifier, bytes calldata publicValues, bytes calldata proofBytes)
        external
        returns (address, uint256, bytes32, bytes32, bytes32)
    {
        return verifier.verifyAndConsume(publicValues, proofBytes);
    }
}

contract ControlledPnokReleaseVerifierV1Test is Test {
    uint256 internal constant SIGNER_KEY = 0xA11CE;
    bytes32 internal constant ROUTE_BINDING = keccak256("pnok-controlled-route-epoch-1");
    bytes32 internal constant PFTL_CHAIN_ID = keccak256("postfiat-controlled-mainnet");
    bytes32 internal constant PFTL_GENESIS_HASH = keccak256("pftl-genesis");

    ControlledPnokReleaseVerifierV1 internal verifier;
    VerifierCallingVault internal vault;

    function setUp() public {
        verifier =
            new ControlledPnokReleaseVerifierV1(vm.addr(SIGNER_KEY), PFTL_CHAIN_ID, PFTL_GENESIS_HASH, address(this));
        vault = new VerifierCallingVault();
        verifier.bindVault(address(vault));
        verifier.bindRoute(ROUTE_BINDING);
    }

    function test_verifyConsumesCanonicalAuthorizationExactlyOnce() public {
        bytes memory publicValues = _publicValues(block.number + 10);
        bytes memory signature = _sign(publicValues);

        (address recipient, uint256 amount, bytes32 withdrawalId, bytes32 burnTxId, bytes32 packetDigest) =
            vault.verify(verifier, publicValues, signature);

        assertEq(recipient, address(0xB0B));
        assertEq(amount, 10);
        assertEq(withdrawalId, keccak256("withdrawal-1"));
        assertEq(burnTxId, keccak256("burn-1"));
        assertEq(packetDigest, keccak256("packet-1"));
        assertTrue(verifier.consumedWithdrawalIdCommitment(withdrawalId));
        assertTrue(verifier.consumedBurnTxIdCommitment(burnTxId));
        assertTrue(verifier.consumedPacketDigest(packetDigest));

        vm.expectRevert(
            abi.encodeWithSelector(ControlledPnokReleaseVerifierV1.WithdrawalAlreadyConsumed.selector, withdrawalId)
        );
        vault.verify(verifier, publicValues, signature);
    }

    function test_revertIf_callerIsNotBoundVault() public {
        bytes memory publicValues = _publicValues(block.number + 10);
        bytes memory signature = _sign(publicValues);
        vm.expectRevert(abi.encodeWithSelector(ControlledPnokReleaseVerifierV1.NotBoundVault.selector, address(this)));
        verifier.verifyAndConsume(publicValues, signature);
    }

    function test_revertIf_publicValuesHaveTrailingBytes() public {
        bytes memory malformed = bytes.concat(_publicValues(block.number + 10), bytes32(uint256(1)));
        vm.expectRevert(
            abi.encodeWithSelector(
                ControlledPnokReleaseVerifierV1.InvalidPublicValuesLength.selector, uint256(416), malformed.length
            )
        );
        vault.verify(verifier, malformed, "");
    }

    function test_revertIf_routeIsSubstituted() public {
        ControlledPnokReleasePublicValuesV1 memory values = _values(block.number + 10);
        values.routeBinding = keccak256("different-route");
        bytes memory publicValues = abi.encode(values);
        bytes memory signature = _sign(publicValues);
        vm.expectRevert();
        vault.verify(verifier, publicValues, signature);
    }

    function test_revertIf_authorizationExpired() public {
        bytes memory publicValues = _publicValues(block.number + 1);
        bytes memory signature = _sign(publicValues);
        vm.roll(block.number + 2);
        vm.expectRevert();
        vault.verify(verifier, publicValues, signature);
    }

    function test_revertIf_signatureIsForAnotherVerifierDomain() public {
        ControlledPnokReleaseVerifierV1 otherVerifier =
            new ControlledPnokReleaseVerifierV1(vm.addr(SIGNER_KEY), PFTL_CHAIN_ID, PFTL_GENESIS_HASH, address(this));
        VerifierCallingVault otherVault = new VerifierCallingVault();
        otherVerifier.bindVault(address(otherVault));
        otherVerifier.bindRoute(ROUTE_BINDING);

        bytes memory publicValues = _publicValues(block.number + 10);
        bytes memory signature = _sign(publicValues);
        vm.expectRevert();
        otherVault.verify(otherVerifier, publicValues, signature);
    }

    function test_revertIf_vaultIsRebound() public {
        vm.expectRevert(
            abi.encodeWithSelector(ControlledPnokReleaseVerifierV1.VaultAlreadyBound.selector, address(vault))
        );
        verifier.bindVault(address(0xBAD));
    }

    function test_revertIf_routeIsRebound() public {
        vm.expectRevert(
            abi.encodeWithSelector(ControlledPnokReleaseVerifierV1.RouteAlreadyBound.selector, ROUTE_BINDING)
        );
        verifier.bindRoute(keccak256("replacement-route"));
    }

    function test_revertIf_routeIsNotBound() public {
        ControlledPnokReleaseVerifierV1 unbound =
            new ControlledPnokReleaseVerifierV1(vm.addr(SIGNER_KEY), PFTL_CHAIN_ID, PFTL_GENESIS_HASH, address(this));
        VerifierCallingVault unboundVault = new VerifierCallingVault();
        unbound.bindVault(address(unboundVault));
        bytes memory publicValues = _publicValues(block.number + 10);
        vm.expectRevert(ControlledPnokReleaseVerifierV1.RouteNotBound.selector);
        unboundVault.verify(unbound, publicValues, "");
    }

    function test_constantsForbidLiveValueAndDeclareControlledTrust() public view {
        assertFalse(verifier.LIVE_VALUE_ENABLED());
        assertEq(verifier.ROUTE_TRUST_CLASS(), keccak256("CONTROLLED"));
    }

    function _values(uint256 validUntilSourceBlock) internal view returns (ControlledPnokReleasePublicValuesV1 memory) {
        return ControlledPnokReleasePublicValuesV1({
            schema: verifier.PUBLIC_VALUES_SCHEMA(),
            routeBinding: ROUTE_BINDING,
            pftlChainId: PFTL_CHAIN_ID,
            pftlGenesisHash: PFTL_GENESIS_HASH,
            pftlHeight: 123,
            pftlBlockHash: keccak256("pftl-block-123"),
            pftlStateCommitment: keccak256("pftl-state-123"),
            recipient: address(0xB0B),
            amount: 10,
            withdrawalIdCommitment: keccak256("withdrawal-1"),
            burnTxIdCommitment: keccak256("burn-1"),
            packetDigest: keccak256("packet-1"),
            validUntilSourceBlock: uint64(validUntilSourceBlock)
        });
    }

    function _publicValues(uint256 validUntilSourceBlock) internal view returns (bytes memory) {
        return abi.encode(_values(validUntilSourceBlock));
    }

    function _sign(bytes memory publicValues) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_KEY, verifier.authorizationDigest(publicValues));
        return abi.encodePacked(r, s, v);
    }
}
