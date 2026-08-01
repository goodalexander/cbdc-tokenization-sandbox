// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.29;

import {GlobalRegistry} from "@common/GlobalRegistry.sol";
import {Roles} from "@common/Roles.sol";
import {RegistryScript} from "../common/RegistryScript.sol";
import {ControlledPnokReleaseVerifierV1} from "@norges-bank/ControlledPnokReleaseVerifierV1.sol";
import {Wnok} from "@norges-bank/Wnok.sol";
import {IPnokReleaseVerifierV1, IWnokBridgeTokenV1, WnokBridgeVaultV1} from "@norges-bank/WnokBridgeVaultV1.sol";

/// @notice Deploys the explicitly controlled pNOK demo verifier and WNOK
/// vault, binds them once, and grants only the minimum WNOK permissions.
contract PnokBridgeScript is RegistryScript {
    ControlledPnokReleaseVerifierV1 public verifier;
    WnokBridgeVaultV1 public vault;

    function run() public {
        uint256 deployerKey = vm.envUint("PK_DEPLOYER");
        uint256 ownerKey = vm.envUint("PK_NORGES_BANK");
        uint256 checkpointSignerKey = vm.envOr("PK_PNOK_CHECKPOINT", ownerKey);
        address owner = vm.addr(ownerKey);
        address checkpointSigner = vm.addr(checkpointSignerKey);
        address registryAddr = vm.envAddress("REGISTRY_ADDR");
        bytes32 pftlChainId = vm.envBytes32("PNOK_PFTL_CHAIN_ID");
        bytes32 pftlGenesisHash = vm.envBytes32("PNOK_PFTL_GENESIS_HASH");
        string memory verifierRegistryName = vm.envString("PNOK_CONTROLLED_VERIFIER_CONTRACT_NAME");
        string memory vaultRegistryName = vm.envString("PNOK_WNOK_VAULT_CONTRACT_NAME");

        _ensureRegistry(registryAddr, owner);
        GlobalRegistry registry = GlobalRegistry(registryAddr);
        Wnok wnok = Wnok(registry.getContract(vm.envString("WNOK_CONTRACT_NAME")));

        vm.startBroadcast(deployerKey);
        verifier = new ControlledPnokReleaseVerifierV1(checkpointSigner, pftlChainId, pftlGenesisHash, owner);
        vault = new WnokBridgeVaultV1(
            IWnokBridgeTokenV1(address(wnok)), IPnokReleaseVerifierV1(address(verifier)), address(wnok).codehash, owner
        );
        vm.stopBroadcast();

        vm.startBroadcast(ownerKey);
        verifier.bindVault(address(vault));
        wnok.add(address(vault));
        wnok.grantRole(Roles.TRANSFER_FROM_ROLE, address(vault));
        registry.setContract(verifierRegistryName, address(verifier));
        registry.setContract(vaultRegistryName, address(vault));
        vm.stopBroadcast();
    }
}
