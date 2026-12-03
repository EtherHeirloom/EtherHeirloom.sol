// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import "forge-std/Test.sol";
import "../contracts/EtherHeirloom.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract CoverageToken is ERC20 {
    constructor() ERC20("Coverage", "COV") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @notice A wallet contract that can switch between accepting and rejecting ETH.
contract SwitchableWallet {
    bool public rejectEth;
    EtherHeirloom public heirloom;

    constructor(EtherHeirloom _heirloom) {
        heirloom = _heirloom;
    }

    function setReject(bool r) external {
        rejectEth = r;
    }

    receive() external payable {
        require(!rejectEth, "no ETH");
    }

    function approve(IERC20 token, uint256 amount) external {
        token.approve(address(heirloom), amount);
    }

    function setup(address[] calldata heirs, uint16[] calldata shares, uint256 delay) external payable {
        heirloom.setupLegacies{value: msg.value}(heirs, shares, delay);
    }

    function reset(uint256 delay) external payable {
        heirloom.resetDeadline{value: msg.value}(delay);
    }

    function claim(address owner, address heir, address[] calldata tokens) external payable {
        heirloom.claimLegacies{value: msg.value}(owner, heir, tokens);
    }

    function updateFeeRecipient(address r) external {
        heirloom.updateFeeRecipient(r);
    }
}

/**
 * @title Branch coverage
 * @notice Covers the remaining reachable error and edge branches of the deployed contract
 *         (fee and refund failures, constructor checks, list re-indexing, pagination edges).
 *         The contract itself is unchanged.
 */
contract Test20_BranchCoverage is Test {
    EtherHeirloom internal heirloom;
    CoverageToken internal token;

    address internal owner = makeAddr("owner");
    address internal owner2 = makeAddr("owner2");
    address internal heirA = makeAddr("heirA");
    address internal heirB = makeAddr("heirB");
    address internal feeRecipient = makeAddr("feeRecipient");

    uint256 internal constant SETUP_FEE = 0.003 ether;
    uint256 internal constant OPERATION_FEE = 0.001 ether;
    uint256 internal constant EXTENSION_FEE = 0.0005 ether;

    function setUp() public {
        heirloom = new EtherHeirloom(feeRecipient, SETUP_FEE, OPERATION_FEE, EXTENSION_FEE);
        token = new CoverageToken();
        vm.deal(owner, 10 ether);
        vm.deal(owner2, 10 ether);
    }

    function _one(address heir) internal pure returns (address[] memory h, uint16[] memory s) {
        h = new address[](1);
        h[0] = heir;
        s = new uint16[](1);
        s[0] = 10_000;
    }

    function _tokens() internal view returns (address[] memory t) {
        t = new address[](1);
        t[0] = address(token);
    }

    // ---------------------------------------------------------------- constructor

    function test_Constructor_RejectsZeroFeeRecipient() public {
        vm.expectRevert(EtherHeirloom.InvalidFeeRecipient.selector);
        new EtherHeirloom(address(0), SETUP_FEE, OPERATION_FEE, EXTENSION_FEE);
    }

    // ---------------------------------------------------------------- setupLegacies

    function test_Setup_RejectsEmptyHeirList() public {
        vm.prank(owner);
        vm.expectRevert(EtherHeirloom.NoBeneficiariesProvided.selector);
        heirloom.setupLegacies{value: SETUP_FEE}(new address[](0), new uint16[](0), 1 days);
    }

    function test_Setup_RevertsWhenSurplusCannotBeRefunded() public {
        SwitchableWallet w = new SwitchableWallet(heirloom);
        vm.deal(address(w), 1 ether);
        w.setReject(true);
        (address[] memory h, uint16[] memory s) = _one(heirA);
        vm.expectRevert(EtherHeirloom.RefundFailed.selector);
        w.setup{value: SETUP_FEE + 1}(h, s, 1 days);
    }

    function test_Setup_RevertsWhenFeeRecipientRejectsEth() public {
        SwitchableWallet recipient = new SwitchableWallet(heirloom);
        vm.prank(feeRecipient);
        heirloom.updateFeeRecipient(address(recipient));
        recipient.setReject(true);

        (address[] memory h, uint16[] memory s) = _one(heirA);
        vm.prank(owner);
        vm.expectRevert(EtherHeirloom.FeeTransferFailed.selector);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);
    }

    // ---------------------------------------------------------------- resetDeadline

    function test_Reset_RevertsWhenFeeRecipientRejectsEth() public {
        (address[] memory h, uint16[] memory s) = _one(heirA);
        vm.prank(owner);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);

        SwitchableWallet recipient = new SwitchableWallet(heirloom);
        vm.prank(feeRecipient);
        heirloom.updateFeeRecipient(address(recipient));
        recipient.setReject(true);

        vm.prank(owner);
        vm.expectRevert(EtherHeirloom.FeeTransferFailed.selector);
        heirloom.resetDeadline{value: EXTENSION_FEE}(2 days);
    }

    function test_Reset_RevertsWhenSurplusCannotBeRefunded() public {
        SwitchableWallet w = new SwitchableWallet(heirloom);
        vm.deal(address(w), 1 ether);
        (address[] memory h, uint16[] memory s) = _one(heirA);
        w.setup{value: SETUP_FEE}(h, s, 1 days);

        w.setReject(true);
        vm.expectRevert(EtherHeirloom.RefundFailed.selector);
        w.reset{value: EXTENSION_FEE + 1}(2 days);
    }

    // ---------------------------------------------------------------- claimLegacies

    function _readyToClaim() internal {
        token.mint(owner, 1_000e18);
        vm.prank(owner);
        token.approve(address(heirloom), type(uint256).max);
        (address[] memory h, uint16[] memory s) = _one(heirA);
        vm.prank(owner);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);
        skip(1 days);
    }

    function test_Claim_RevertsWhenFeeRecipientRejectsEth_AndNothingMoves() public {
        _readyToClaim();
        SwitchableWallet recipient = new SwitchableWallet(heirloom);
        vm.prank(feeRecipient);
        heirloom.updateFeeRecipient(address(recipient));
        recipient.setReject(true);

        vm.deal(heirA, 1 ether);
        vm.prank(heirA);
        vm.expectRevert(EtherHeirloom.FeeTransferFailed.selector);
        heirloom.claimLegacies{value: OPERATION_FEE}(owner, heirA, _tokens());
        assertEq(token.balanceOf(heirA), 0, "whole transaction reverted");
        assertEq(token.balanceOf(owner), 1_000e18);

        // Known limitation, recoverable: the recipient points fees to an address that accepts ETH.
        recipient.updateFeeRecipient(feeRecipient);
        vm.prank(heirA);
        heirloom.claimLegacies{value: OPERATION_FEE}(owner, heirA, _tokens());
        assertEq(token.balanceOf(heirA), 1_000e18);
    }

    function test_Claim_RevertsWhenCallerCannotTakeRefund() public {
        _readyToClaim();
        SwitchableWallet caller = new SwitchableWallet(heirloom);
        vm.deal(address(caller), 1 ether);
        caller.setReject(true);
        vm.expectRevert(EtherHeirloom.RefundFailed.selector);
        caller.claim{value: OPERATION_FEE + 1}(owner, heirA, _tokens());
    }

    // ---------------------------------------------------------------- list re-indexing

    /// The heir is in two owners' plans; when the first owner removes the heir, the heir's
    /// list of owners is re-indexed and the second plan keeps working.
    function test_RemovingHeirFromOnePlan_ReindexesHeirsOwnerList() public {
        (address[] memory h, uint16[] memory s) = _one(heirA);
        vm.prank(owner);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);
        vm.prank(owner2);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);

        // owner replaces heirA with heirB: heirA's owner list [owner, owner2] -> [owner2]
        (address[] memory h2, uint16[] memory s2) = _one(heirB);
        vm.prank(owner);
        heirloom.setupLegacies{value: SETUP_FEE}(h2, s2, 1 days);

        EtherHeirloom.LegacyAccount[] memory forA = heirloom.getHeirloomsForBeneficiary(heirA, 0, 10);
        assertEq(forA.length, 1);
        assertEq(forA[0].owner, owner2);
        assertEq(forA[0].beneficiaryIndex, 0, "moved into the freed slot");

        // the moved plan still delivers
        token.mint(owner2, 100e18);
        vm.prank(owner2);
        token.approve(address(heirloom), type(uint256).max);
        skip(1 days);
        vm.deal(heirA, 1 ether);
        vm.prank(heirA);
        heirloom.claimLegacies{value: OPERATION_FEE}(owner2, heirA, _tokens());
        assertEq(token.balanceOf(heirA), 100e18);

        // and removing heirA from owner2's plan later empties the list cleanly
        vm.prank(owner2);
        heirloom.setupLegacies{value: SETUP_FEE}(h2, s2, 1 days);
        assertEq(heirloom.getHeirloomsForBeneficiary(heirA, 0, 10).length, 0);
    }

    // ---------------------------------------------------------------- pagination

    function test_GetHeirloomsByOwner_PaginationEdges() public {
        assertEq(heirloom.getHeirloomsByOwner(owner, 0, 10).length, 0, "no plan");

        address[] memory h = new address[](3);
        h[0] = heirA;
        h[1] = heirB;
        h[2] = makeAddr("heirC");
        uint16[] memory s = new uint16[](3);
        s[0] = 5_000;
        s[1] = 3_000;
        s[2] = 2_000;
        vm.prank(owner);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);

        assertEq(heirloom.getHeirloomsByOwner(owner, 0, 0).length, 0, "limit 0");
        assertEq(heirloom.getHeirloomsByOwner(owner, 3, 10).length, 0, "offset past end");
        assertEq(heirloom.getHeirloomsByOwner(owner, 1, 10).length, 2, "tail");
        EtherHeirloom.LegacyAccount[] memory page = heirloom.getHeirloomsByOwner(owner, 1, 1);
        assertEq(page.length, 1);
        assertEq(page[0].beneficiary, heirB);
    }

    function test_GetHeirloomsForBeneficiary_PaginationEdges() public {
        assertEq(heirloom.getHeirloomsForBeneficiary(heirA, 0, 10).length, 0, "no plans");
        (address[] memory h, uint16[] memory s) = _one(heirA);
        vm.prank(owner);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);
        vm.prank(owner2);
        heirloom.setupLegacies{value: SETUP_FEE}(h, s, 1 days);

        assertEq(heirloom.getHeirloomsForBeneficiary(heirA, 0, 0).length, 0, "limit 0");
        assertEq(heirloom.getHeirloomsForBeneficiary(heirA, 2, 10).length, 0, "offset past end");
        EtherHeirloom.LegacyAccount[] memory page = heirloom.getHeirloomsForBeneficiary(heirA, 1, 5);
        assertEq(page.length, 1);
        assertEq(page[0].owner, owner2);
    }
}
