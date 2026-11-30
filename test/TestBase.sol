// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal Foundry cheatcode surface + assertions, declared directly
///         so the test suite needs no external library dependency.

interface CheatCodes {
    function warp(uint256 newTimestamp) external;
    function prank(address account) external;
    function startPrank(address account) external;
    function stopPrank() external;
    function expectRevert(bytes4 selector) external;
    function expectRevert() external;
    function createSelectFork(string calldata urlOrAlias) external returns (uint256 forkId);
}

abstract contract TestBase {
    CheatCodes internal constant vm = CheatCodes(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    function fail(string memory message) internal pure {
        revert(string.concat("ASSERT: ", message));
    }

    function assertTrue(bool condition, string memory message) internal pure {
        if (!condition) fail(message);
    }

    function assertEq(uint256 actual, uint256 expected, string memory message) internal pure {
        if (actual != expected) {
            fail(string.concat(message, " (expected ", _toString(expected), ", got ", _toString(actual), ")"));
        }
    }

    function assertEq(address actual, address expected, string memory message) internal pure {
        if (actual != expected) fail(message);
    }

    function _toString(uint256 value) internal pure returns (string memory) {
        if (value == 0) return "0";
        uint256 temp = value;
        uint256 digits;
        while (temp != 0) {
            digits++;
            temp /= 10;
        }
        bytes memory buffer = new bytes(digits);
        while (value != 0) {
            digits -= 1;
            buffer[digits] = bytes1(uint8(48 + uint256(value % 10)));
            value /= 10;
        }
        return string(buffer);
    }
}
