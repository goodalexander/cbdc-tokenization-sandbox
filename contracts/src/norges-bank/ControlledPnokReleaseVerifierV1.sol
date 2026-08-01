// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IPnokReleaseVerifierV1} from "@norges-bank/WnokBridgeVaultV1.sol";

/// @notice Canonical public values signed by the controlled PFTL checkpoint
/// operator for one pNOK burn. Every field is static ABI encoded, making the
/// accepted encoding exactly 13 words (416 bytes).
struct ControlledPnokReleasePublicValuesV1 {
    bytes32 schema;
    bytes32 routeBinding;
    bytes32 pftlChainId;
    bytes32 pftlGenesisHash;
    uint64 pftlHeight;
    bytes32 pftlBlockHash;
    bytes32 pftlStateCommitment;
    address recipient;
    uint256 amount;
    bytes32 withdrawalIdCommitment;
    bytes32 burnTxIdCommitment;
    bytes32 packetDigest;
    uint64 validUntilSourceBlock;
}

/// @title Controlled pNOK release verifier for the Norges Bank sandbox demo
/// @notice Accepts a domain-separated signature from one pinned checkpoint
/// signer and consumes the exact PFTL burn commitments once.
/// @dev This is deliberately a CONTROLLED, no-live-value verifier. It is not
/// a PFTL finality proof and must never be used by a Tier-4 route epoch.
contract ControlledPnokReleaseVerifierV1 is IPnokReleaseVerifierV1 {
    error NotOwner();
    error NotBoundVault(address caller);
    error ZeroAddress(bytes32 field);
    error ZeroCommitment(bytes32 field);
    error VaultAlreadyBound(address vault);
    error RouteAlreadyBound(bytes32 routeBinding);
    error RouteNotBound();
    error InvalidPublicValuesLength(uint256 expected, uint256 actual);
    error InvalidSchema(bytes32 expected, bytes32 actual);
    error InvalidRouteBinding(bytes32 expected, bytes32 actual);
    error InvalidPftlChainId(bytes32 expected, bytes32 actual);
    error InvalidPftlGenesisHash(bytes32 expected, bytes32 actual);
    error InvalidPftlHeight();
    error InvalidAmount();
    error AuthorizationExpired(uint64 validUntilSourceBlock, uint256 currentSourceBlock);
    error InvalidCheckpointSigner(address expected, address actual);
    error WithdrawalAlreadyConsumed(bytes32 withdrawalIdCommitment);
    error BurnAlreadyConsumed(bytes32 burnTxIdCommitment);
    error PacketAlreadyConsumed(bytes32 packetDigest);

    event VaultBound(address indexed vault);
    event RouteBound(bytes32 indexed routeBinding);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event ControlledReleaseConsumed(
        bytes32 indexed withdrawalIdCommitment,
        bytes32 indexed burnTxIdCommitment,
        bytes32 indexed packetDigest,
        uint64 pftlHeight
    );

    bytes32 public constant PUBLIC_VALUES_SCHEMA = keccak256("postfiat.pnok.controlled_release.public_values.v1");
    bytes32 public constant AUTHORIZATION_DOMAIN = keccak256("postfiat.pnok.controlled_release.authorization.v1");
    bytes32 public constant ROUTE_TRUST_CLASS = keccak256("CONTROLLED");
    bool public constant LIVE_VALUE_ENABLED = false;
    uint256 public constant PUBLIC_VALUES_LENGTH = 13 * 32;

    address public immutable checkpointSigner;
    bytes32 public routeBinding;
    bytes32 public immutable pftlChainId;
    bytes32 public immutable pftlGenesisHash;

    address public owner;
    address public boundVault;

    mapping(bytes32 withdrawalIdCommitment => bool consumed) public consumedWithdrawalIdCommitment;
    mapping(bytes32 burnTxIdCommitment => bool consumed) public consumedBurnTxIdCommitment;
    mapping(bytes32 packetDigest => bool consumed) public consumedPacketDigest;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address checkpointSigner_, bytes32 pftlChainId_, bytes32 pftlGenesisHash_, address initialOwner) {
        if (checkpointSigner_ == address(0)) revert ZeroAddress("checkpoint_signer");
        if (pftlChainId_ == bytes32(0)) revert ZeroCommitment("pftl_chain_id");
        if (pftlGenesisHash_ == bytes32(0)) revert ZeroCommitment("pftl_genesis_hash");
        if (initialOwner == address(0)) revert ZeroAddress("owner");

        checkpointSigner = checkpointSigner_;
        pftlChainId = pftlChainId_;
        pftlGenesisHash = pftlGenesisHash_;
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    /// @notice Bind the only vault allowed to consume authorizations. This is
    /// intentionally one-shot so an administrator cannot redirect a signed
    /// PFTL burn to a replacement vault.
    function bindVault(address vault) external onlyOwner {
        if (vault == address(0)) revert ZeroAddress("vault");
        if (boundVault != address(0)) revert VaultAlreadyBound(boundVault);
        boundVault = vault;
        emit VaultBound(vault);
    }

    /// @notice Bind the governed route after the verifier and vault runtime
    /// code hashes are known. Releases fail closed until this one-shot binding
    /// is complete, and the binding can never be replaced afterward.
    function bindRoute(bytes32 routeBinding_) external onlyOwner {
        if (routeBinding_ == bytes32(0)) revert ZeroCommitment("route_binding");
        if (routeBinding != bytes32(0)) revert RouteAlreadyBound(routeBinding);
        routeBinding = routeBinding_;
        emit RouteBound(routeBinding_);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress("owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /// @notice Compute the exact digest the controlled checkpoint key signs.
    /// The source chain, verifier, and bound vault are part of the domain.
    function authorizationDigest(bytes calldata publicValues) public view returns (bytes32) {
        return
            keccak256(
                abi.encode(AUTHORIZATION_DOMAIN, block.chainid, address(this), boundVault, keccak256(publicValues))
            );
    }

    function verifyAndConsume(bytes calldata publicValues, bytes calldata proofBytes)
        external
        returns (
            address recipient,
            uint256 amount,
            bytes32 withdrawalIdCommitment,
            bytes32 burnTxIdCommitment,
            bytes32 packetDigest
        )
    {
        if (msg.sender != boundVault || boundVault == address(0)) {
            revert NotBoundVault(msg.sender);
        }
        if (routeBinding == bytes32(0)) revert RouteNotBound();
        if (publicValues.length != PUBLIC_VALUES_LENGTH) {
            revert InvalidPublicValuesLength(PUBLIC_VALUES_LENGTH, publicValues.length);
        }

        ControlledPnokReleasePublicValuesV1 memory values =
            abi.decode(publicValues, (ControlledPnokReleasePublicValuesV1));
        if (values.schema != PUBLIC_VALUES_SCHEMA) revert InvalidSchema(PUBLIC_VALUES_SCHEMA, values.schema);
        if (values.routeBinding != routeBinding) revert InvalidRouteBinding(routeBinding, values.routeBinding);
        if (values.pftlChainId != pftlChainId) revert InvalidPftlChainId(pftlChainId, values.pftlChainId);
        if (values.pftlGenesisHash != pftlGenesisHash) {
            revert InvalidPftlGenesisHash(pftlGenesisHash, values.pftlGenesisHash);
        }
        if (values.pftlHeight == 0) revert InvalidPftlHeight();
        if (values.pftlBlockHash == bytes32(0)) revert ZeroCommitment("pftl_block_hash");
        if (values.pftlStateCommitment == bytes32(0)) revert ZeroCommitment("pftl_state_commitment");
        if (values.recipient == address(0)) revert ZeroAddress("recipient");
        if (values.amount == 0) revert InvalidAmount();
        if (values.withdrawalIdCommitment == bytes32(0)) revert ZeroCommitment("withdrawal_id");
        if (values.burnTxIdCommitment == bytes32(0)) revert ZeroCommitment("burn_tx_id");
        if (values.packetDigest == bytes32(0)) revert ZeroCommitment("packet_digest");
        if (block.number > values.validUntilSourceBlock) {
            revert AuthorizationExpired(values.validUntilSourceBlock, block.number);
        }

        address recoveredSigner = ECDSA.recover(authorizationDigest(publicValues), proofBytes);
        if (recoveredSigner != checkpointSigner) {
            revert InvalidCheckpointSigner(checkpointSigner, recoveredSigner);
        }
        if (consumedWithdrawalIdCommitment[values.withdrawalIdCommitment]) {
            revert WithdrawalAlreadyConsumed(values.withdrawalIdCommitment);
        }
        if (consumedBurnTxIdCommitment[values.burnTxIdCommitment]) {
            revert BurnAlreadyConsumed(values.burnTxIdCommitment);
        }
        if (consumedPacketDigest[values.packetDigest]) {
            revert PacketAlreadyConsumed(values.packetDigest);
        }

        consumedWithdrawalIdCommitment[values.withdrawalIdCommitment] = true;
        consumedBurnTxIdCommitment[values.burnTxIdCommitment] = true;
        consumedPacketDigest[values.packetDigest] = true;
        emit ControlledReleaseConsumed(
            values.withdrawalIdCommitment, values.burnTxIdCommitment, values.packetDigest, values.pftlHeight
        );

        return (
            values.recipient,
            values.amount,
            values.withdrawalIdCommitment,
            values.burnTxIdCommitment,
            values.packetDigest
        );
    }
}
