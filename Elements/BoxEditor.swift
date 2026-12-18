//
//  BoxEditor.swift
//  Fluid
//

import Foundation
import simd

final class BoxEditor {
    enum InteractionMode {
        case resizing
        case translating
        case drawing
        case extruding
    }
    
    struct InteractionState {
        var mode: InteractionMode
        var boxIndex: Int
        var axis: Int
        var side: Float
        var point: SIMD3<Float>
        var startMin: SIMD3<Float>
        var startMax: SIMD3<Float>
    }
    
    struct BoxIntersection {
        var boxIndex: Int
        var t: Float
        var axis: Int
        var side: Float // -1.0 or 1.0
        var point: SIMD3<Float>
    }
    
    struct PlaneIntersection {
        var axis: Int
        var side: Float // -1.0 or 1.0
        var point: SIMD3<Float>
    }

    var boxes: [FluidBox] = []
    var interactionState: InteractionState? = nil
    let gridSize: SIMD3<Float>
    var onChange: () -> Void = {}
    
    init(gridSize: SIMD3<Float>) {
        self.gridSize = gridSize
    }
    
    private func quantize(_ x: Float, step: Float = 1.0) -> Float {
        return round(x / step) * step
    }
    
    private func quantizeVector(_ v: SIMD3<Float>, step: Float = 1.0) -> SIMD3<Float> {
        return SIMD3<Float>(quantize(v.x, step: step), quantize(v.y, step: step), quantize(v.z, step: step))
    }
    
    private func clampVector(_ v: SIMD3<Float>, minVal: SIMD3<Float>, maxVal: SIMD3<Float>) -> SIMD3<Float> {
        return SIMD3<Float>(
            min(max(v.x, minVal.x), maxVal.x),
            min(max(v.y, minVal.y), maxVal.y),
            min(max(v.z, minVal.z), maxVal.z)
        )
    }
    
    private func exclusiveAABBOverlap(_ a: FluidBox, _ b: FluidBox) -> Bool {
        return a.min.x < b.max.x && a.max.x > b.min.x &&
               a.min.y < b.max.y && a.max.y > b.min.y &&
               a.min.z < b.max.z && a.max.z > b.min.z
    }
    
    private func rayBoxIntersection(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>, box: FluidBox, boxIndex: Int) -> BoxIntersection? {
        var lowT: Float = -.infinity
        var highT: Float = .infinity
        var intersectionAxis = 0
        
        let minArr = [box.min.x, box.min.y, box.min.z]
        let maxArr = [box.max.x, box.max.y, box.max.z]
        let orgArr = [rayOrigin.x, rayOrigin.y, rayOrigin.z]
        let dirArr = [rayDirection.x, rayDirection.y, rayDirection.z]
        
        for i in 0..<3 {
            if abs(dirArr[i]) < 0.000001 {
                if orgArr[i] < minArr[i] || orgArr[i] > maxArr[i] {
                    return nil
                }
                continue
            }
            var t1 = (minArr[i] - orgArr[i]) / dirArr[i]
            var t2 = (maxArr[i] - orgArr[i]) / dirArr[i]
            
            if t1 > t2 {
                swap(&t1, &t2)
            }
            
            if t2 < lowT || t1 > highT {
                return nil
            }
            
            if t1 > lowT {
                lowT = t1
                intersectionAxis = i
            }
            if t2 < highT {
                highT = t2
            }
        }
        
        if lowT > highT || lowT < 0 {
            return nil
        }
        
        let point = rayOrigin + rayDirection * lowT
        let side: Float = dirArr[intersectionAxis] > 0 ? -1.0 : 1.0
        
        return BoxIntersection(boxIndex: boxIndex, t: lowT, axis: intersectionAxis, side: side, point: point)
    }
    
    func getBoxIntersection(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>) -> BoxIntersection? {
        var bestIntersection: BoxIntersection? = nil
        var bestT: Float = .infinity
        
        for i in 0..<boxes.count {
            if let intersection = rayBoxIntersection(rayOrigin: rayOrigin, rayDirection: rayDirection, box: boxes[i], boxIndex: i) {
                if intersection.t < bestT {
                    bestT = intersection.t
                    bestIntersection = intersection
                }
            }
        }
        return bestIntersection
    }
    
    func getBoundingPlaneIntersection(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>) -> PlaneIntersection? {
        let gridDimensions = [gridSize.x, gridSize.y, gridSize.z]
        let orgArr = [rayOrigin.x, rayOrigin.y, rayOrigin.z]
        let dirArr = [rayDirection.x, rayDirection.y, rayDirection.z]
        
        var bestIntersection: PlaneIntersection? = nil
        var bestT: Float = .infinity
        
        for axis in 0..<3 {
            for sideVal in [-1.0, 1.0] {
                let side = Float(sideVal)
                let frontFacing = (side == -1.0) ? (dirArr[axis] < 0) : (dirArr[axis] > 0)
                if frontFacing {
                    let planeCoordinate = (side == -1.0) ? 0.0 : gridDimensions[axis]
                    if abs(dirArr[axis]) > 0.000001 {
                        let t = (planeCoordinate - orgArr[axis]) / dirArr[axis]
                        if t > 0 && t < bestT {
                            let intersectionPoint = rayOrigin + rayDirection * t
                            
                            var withinBounds = true
                            for i in 0..<3 {
                                let coord = [intersectionPoint.x, intersectionPoint.y, intersectionPoint.z][i]
                                if coord < -0.001 || coord > gridDimensions[i] + 0.001 {
                                    withinBounds = false
                                    break
                                }
                            }
                            
                            if withinBounds {
                                bestT = t
                                bestIntersection = PlaneIntersection(axis: axis, side: side, point: intersectionPoint)
                            }
                        }
                    }
                }
            }
        }
        return bestIntersection
    }
    
    private func closestPointsOnLines(
        line1Origin: SIMD3<Float>,
        line1Direction: SIMD3<Float>,
        line2Origin: SIMD3<Float>,
        line2Direction: SIMD3<Float>
    ) -> (SIMD3<Float>, SIMD3<Float>) {
        let w0 = line1Origin - line2Origin
        let a = dot(line1Direction, line1Direction)
        let b = dot(line1Direction, line2Direction)
        let c = dot(line2Direction, line2Direction)
        let d = dot(line1Direction, w0)
        let e = dot(line2Direction, w0)
        
        let denom = a * c - b * b
        if abs(denom) < 0.000001 {
            return (line1Origin, line2Origin)
        }
        
        let t1 = (b * e - c * d) / denom
        let t2 = (a * e - b * d) / denom
        
        let p1 = line1Origin + line1Direction * t1
        let p2 = line2Origin + line2Direction * t2
        return (p1, p2)
    }
    
    func mouseDown(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>, isSpacePressed: Bool, isShiftPressed: Bool) {
        if isSpacePressed { return }
        
        if let state = interactionState, state.mode == .extruding {
            let box = boxes[state.boxIndex]
            if box.volume == 0 {
                boxes.remove(at: state.boxIndex)
            }
            interactionState = nil
            onChange()
            return
        }
        
        if let intersection = getBoxIntersection(rayOrigin: rayOrigin, rayDirection: rayDirection) {
            let box = boxes[intersection.boxIndex]
            if isShiftPressed {
                interactionState = InteractionState(
                    mode: .translating,
                    boxIndex: intersection.boxIndex,
                    axis: intersection.axis,
                    side: intersection.side,
                    point: intersection.point,
                    startMin: box.min,
                    startMax: box.max
                )
            } else {
                interactionState = InteractionState(
                    mode: .resizing,
                    boxIndex: intersection.boxIndex,
                    axis: intersection.axis,
                    side: intersection.side,
                    point: intersection.point,
                    startMin: box.min,
                    startMax: box.max
                )
            }
            onChange()
        } else {
            if let planeIntersection = getBoundingPlaneIntersection(rayOrigin: rayOrigin, rayDirection: rayDirection) {
                var point = planeIntersection.point
                point = quantizeVector(point, step: 1.0)
                point = clampVector(point, minVal: .zero, maxVal: gridSize)
                
                let newBox = FluidBox(min: point, max: point)
                boxes.append(newBox)
                
                interactionState = InteractionState(
                    mode: .drawing,
                    boxIndex: boxes.count - 1,
                    axis: planeIntersection.axis,
                    side: planeIntersection.side,
                    point: planeIntersection.point,
                    startMin: point,
                    startMax: point
                )
                onChange()
            }
        }
    }
    
    func mouseUp(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>) {
        guard let state = interactionState else { return }
        
        switch state.mode {
        case .resizing:
            let box = boxes[state.boxIndex]
            if box.volume == 0 {
                boxes.remove(at: state.boxIndex)
            }
            interactionState = nil
            onChange()
            
        case .translating:
            interactionState = nil
            onChange()
            
        case .drawing:
            let box = boxes[state.boxIndex]
            if box.surfaceArea > 0 {
                let planeCoordinate = (state.side == -1.0) ? 0.0 : gridSize[state.axis]
                let t = (planeCoordinate - rayOrigin[state.axis]) / rayDirection[state.axis]
                if t > 0 {
                    var intersection = rayOrigin + rayDirection * t
                    intersection = quantizeVector(intersection, step: 1.0)
                    
                    var clampedIntersection = intersection
                    for i in 0..<3 {
                        let cMin = box.min[i]
                        let cMax = box.max[i]
                        clampedIntersection[i] = min(max(intersection[i], 0.0), gridSize[i])
                        clampedIntersection[i] = min(max(clampedIntersection[i], cMin), cMax)
                    }
                    
                    interactionState = InteractionState(
                        mode: .extruding,
                        boxIndex: state.boxIndex,
                        axis: state.axis,
                        side: state.side * -1.0,
                        point: clampedIntersection,
                        startMin: box.min,
                        startMax: box.max
                    )
                } else {
                    boxes.remove(at: state.boxIndex)
                    interactionState = nil
                }
            } else {
                boxes.remove(at: state.boxIndex)
                interactionState = nil
            }
            onChange()
            
        case .extruding:
            break
        }
    }
    
    func mouseMoved(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>) {
        guard let state = interactionState else { return }
        
        switch state.mode {
        case .resizing, .extruding:
            let dragLineOrigin = state.point
            var dragLineDirection = SIMD3<Float>.zero
            dragLineDirection[state.axis] = 1.0
            
            let closestPoints = closestPointsOnLines(
                line1Origin: dragLineOrigin,
                line1Direction: dragLineDirection,
                line2Origin: rayOrigin,
                line2Direction: rayDirection
            )
            
            var newCoordinate = closestPoints.0[state.axis]
            newCoordinate = quantize(newCoordinate, step: 1.0)
            
            var box = boxes[state.boxIndex]
            let axis = state.axis
            let side = state.side
            
            if side == -1.0 {
                box.min[axis] = max(min(newCoordinate, box.max[axis]), 0.0)
            } else if side == 1.0 {
                box.max[axis] = min(max(newCoordinate, box.min[axis]), gridSize[axis])
            }
            
            for i in 0..<boxes.count {
                if i == state.boxIndex { continue }
                let otherBox = boxes[i]
                if exclusiveAABBOverlap(box, otherBox) {
                    if side == -1.0 {
                        box.min[axis] = otherBox.max[axis]
                    } else if side == 1.0 {
                        box.max[axis] = otherBox.min[axis]
                    }
                }
            }
            
            boxes[state.boxIndex] = box
            onChange()
            
        case .translating:
            let dragLineOrigin = state.point
            var dragLineDirection = SIMD3<Float>.zero
            dragLineDirection[state.axis] = 1.0
            
            let closestPoints = closestPointsOnLines(
                line1Origin: dragLineOrigin,
                line1Direction: dragLineDirection,
                line2Origin: rayOrigin,
                line2Direction: rayDirection
            )
            
            var newCoordinate = closestPoints.0[state.axis]
            newCoordinate = quantize(newCoordinate, step: 1.0)
            
            var box = boxes[state.boxIndex]
            let axis = state.axis
            let side = state.side
            
            let length = state.startMax[axis] - state.startMin[axis]
            
            if side == -1.0 {
                box.min[axis] = newCoordinate
                box.max[axis] = newCoordinate + length
            } else if side == 1.0 {
                box.max[axis] = newCoordinate
                box.min[axis] = newCoordinate - length
            }
            
            if box.min[axis] < 0 {
                box.min[axis] = 0
                box.max[axis] = length
            }
            if box.max[axis] > gridSize[axis] {
                box.max[axis] = gridSize[axis]
                box.min[axis] = gridSize[axis] - length
            }
            
            let translationDirection: Float = (side == -1.0) ? (newCoordinate < state.startMin[axis] ? -1.0 : 1.0) : (newCoordinate < state.startMax[axis] ? -1.0 : 1.0)
            
            var sweptBox = box
            sweptBox.min[axis] = state.startMin[axis]
            sweptBox.max[axis] = state.startMax[axis]
            
            if translationDirection == 1.0 {
                sweptBox.max[axis] = box.max[axis]
            } else if translationDirection == -1.0 {
                sweptBox.min[axis] = box.min[axis]
            }
            
            for i in 0..<boxes.count {
                if i == state.boxIndex { continue }
                let otherBox = boxes[i]
                if exclusiveAABBOverlap(sweptBox, otherBox) {
                    if translationDirection == -1.0 {
                        box.min[axis] = otherBox.max[axis]
                        box.max[axis] = otherBox.max[axis] + length
                    } else if translationDirection == 1.0 {
                        box.max[axis] = otherBox.min[axis]
                        box.min[axis] = otherBox.min[axis] - length
                    }
                }
            }
            
            boxes[state.boxIndex] = box
            onChange()
            
        case .drawing:
            let axis = state.axis
            let side = state.side
            let startPoint = state.point
            
            let planeCoordinate = (side == -1.0) ? 0.0 : gridSize[axis]
            let t = (planeCoordinate - rayOrigin[axis]) / rayDirection[axis]
            
            if t > 0 {
                var intersection = rayOrigin + rayDirection * t
                intersection = quantizeVector(intersection, step: 1.0)
                
                var minP = SIMD3<Float>(
                    min(startPoint.x, intersection.x),
                    min(startPoint.y, intersection.y),
                    min(startPoint.z, intersection.z)
                )
                var maxP = SIMD3<Float>(
                    max(startPoint.x, intersection.x),
                    max(startPoint.y, intersection.y),
                    max(startPoint.z, intersection.z)
                )
                
                minP = clampVector(minP, minVal: .zero, maxVal: gridSize)
                maxP = clampVector(maxP, minVal: .zero, maxVal: gridSize)
                
                var sweptBox = FluidBox(min: minP, max: maxP)
                if side == -1.0 {
                    sweptBox.max[axis] = 0.1
                } else {
                    sweptBox.min[axis] = gridSize[axis] - 0.1
                }
                
                for i in 0..<boxes.count {
                    if i == state.boxIndex { continue }
                    let otherBox = boxes[i]
                    if exclusiveAABBOverlap(sweptBox, otherBox) {
                        var smallestOverlap: Float = .infinity
                        var smallestOverlapAxis = -1
                        
                        for a in 0..<3 {
                            if a != axis {
                                let overlap = min(maxP[a], otherBox.max[a]) - max(minP[a], otherBox.min[a])
                                if overlap > 0 && overlap < smallestOverlap && (startPoint[a] < otherBox.min[a] || startPoint[a] > otherBox.max[a]) {
                                    smallestOverlap = overlap
                                    smallestOverlapAxis = a
                                }
                            }
                        }
                        
                        if smallestOverlapAxis != -1 {
                            if intersection[smallestOverlapAxis] > startPoint[smallestOverlapAxis] {
                                maxP[smallestOverlapAxis] = otherBox.min[smallestOverlapAxis]
                            } else {
                                minP[smallestOverlapAxis] = otherBox.max[smallestOverlapAxis]
                            }
                        }
                    }
                }
                
                boxes[state.boxIndex] = FluidBox(min: minP, max: maxP)
                onChange()
            }
        }
    }
}
